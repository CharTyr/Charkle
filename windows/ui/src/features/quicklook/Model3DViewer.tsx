import React, { useEffect, useRef, useState } from 'react';
import {
  ArrowCounterclockwise16Regular,
  Cube24Regular,
  FolderOpen16Regular,
} from '@fluentui/react-icons';
import { getTransport } from '../../api/transport';
import { Button } from '../../design-system';
import type { AssetRecord, QuickLookPreviewMode } from '../../types/domain';

export interface Model3DViewerProps {
  asset: AssetRecord;
  previewMode?: QuickLookPreviewMode;
}

/**
 * Interactive 3D model Quick Look viewer supporting GLB/GLTF/OBJ/STL
 * with top-right format badge & camera reset (1:1 macOS `QuickLookModel3DViewer`).
 */
export const Model3DViewer: React.FC<Model3DViewerProps> = ({
  asset,
  previewMode = 'fillLeft',
}) => {
  const mountRef = useRef<HTMLDivElement | null>(null);
  const resetFnRef = useRef<(() => void) | null>(null);
  const [status, setStatus] = useState<'loading' | 'ready' | 'error'>('loading');
  const [errorMsg, setErrorMsg] = useState<string>('');

  const formatLabel = (
    asset.richMetadata?.model3DFormat ??
    asset.fileName.split('.').pop() ??
    '3D'
  ).toUpperCase();

  useEffect(() => {
    const container = mountRef.current;
    if (!container) return;

    let disposed = false;
    let contextLost = false;
    let rafId = 0;
    let renderer: {
      dispose: () => void;
      forceContextLoss?: () => void;
      setSize: (w: number, h: number) => void;
      render: (s: unknown, c: unknown) => void;
      domElement: HTMLCanvasElement;
    } | null = null;
    let controlsRef: { dispose: () => void } | null = null;
    let sceneRef: import('three').Scene | null = null;
    let resizeObs: ResizeObserver | null = null;
    let detachContextListener: (() => void) | null = null;

    const disposeObject3D = (root: import('three').Object3D | null) => {
      if (!root) return;
      const disposedTextures = new Set<unknown>();
      root.traverse((obj) => {
        const mesh = obj as {
          geometry?: { dispose?: () => void };
          material?: unknown;
        };
        mesh.geometry?.dispose?.();
        const materials = Array.isArray(mesh.material)
          ? mesh.material
          : mesh.material
            ? [mesh.material]
            : [];
        for (const mat of materials) {
          if (!mat || typeof mat !== 'object') continue;
          const matRec = mat as Record<string, unknown>;
          for (const val of Object.values(matRec)) {
            if (
              val &&
              typeof val === 'object' &&
              !disposedTextures.has(val) &&
              'isTexture' in val &&
              (val as { isTexture?: boolean }).isTexture === true
            ) {
              disposedTextures.add(val);
              (val as { dispose?: () => void }).dispose?.();
            }
          }
          (matRec as { dispose?: () => void }).dispose?.();
        }
      });
    };

    const cleanupResources = () => {
      cancelAnimationFrame(rafId);
      rafId = 0;
      resizeObs?.disconnect();
      resizeObs = null;
      detachContextListener?.();
      detachContextListener = null;
      controlsRef?.dispose();
      controlsRef = null;
      disposeObject3D(sceneRef);
      sceneRef = null;
      renderer?.forceContextLoss?.();
      renderer?.dispose();
      renderer = null;
      resetFnRef.current = null;
      container.replaceChildren();
    };

    resetFnRef.current = null;
    setStatus('loading');
    setErrorMsg('');

    const init = async () => {
      try {
        const THREE = await import('three');
        const { OrbitControls } = await import('three/examples/jsm/controls/OrbitControls.js');
        if (disposed) return;

        const width = Math.max(320, container.clientWidth || 640);
        const height = Math.max(240, container.clientHeight || 480);

        const scene = new THREE.Scene();
        sceneRef = scene;
        const camera = new THREE.PerspectiveCamera(45, width / height, 0.05, 2000);
        camera.position.set(2.4, 1.8, 3.2);

        const webgl = new THREE.WebGLRenderer({ antialias: true, alpha: true });
        webgl.setPixelRatio(Math.min(window.devicePixelRatio || 1, 2));
        webgl.setSize(width, height);
        renderer = webgl as unknown as typeof renderer;
        const onContextLost = (ev: Event) => {
          ev.preventDefault();
          contextLost = true;
          cancelAnimationFrame(rafId);
          rafId = 0;
          if (!disposed) {
            setStatus('error');
            setErrorMsg('WebGL 渲染上下文已丢失，请重新打开 3D 预览。');
          }
        };
        webgl.domElement.addEventListener('webglcontextlost', onContextLost, false);
        detachContextListener = () =>
          webgl.domElement.removeEventListener('webglcontextlost', onContextLost, false);
        container.replaceChildren(webgl.domElement);

        const hemi = new THREE.HemisphereLight(0xffffff, 0x3b404c, 1.25);
        scene.add(hemi);
        const keyLight = new THREE.DirectionalLight(0xffffff, 1.15);
        keyLight.position.set(5, 8, 6);
        scene.add(keyLight);
        const fillLight = new THREE.DirectionalLight(0xdbe4ff, 0.5);
        fillLight.position.set(-5, 2, -4);
        scene.add(fillLight);

        const controls = new OrbitControls(camera, webgl.domElement);
        controls.enableDamping = true;
        controls.dampingFactor = 0.08;
        controlsRef = controls;

        const url = getTransport().originalUrl(asset.id);
        const ext = formatLabel.toLowerCase();

        let rootObj: import('three').Object3D;
        if (ext === 'obj') {
          const { OBJLoader } = await import('three/examples/jsm/loaders/OBJLoader.js');
          rootObj = await new OBJLoader().loadAsync(url);
        } else if (ext === 'stl') {
          const { STLLoader } = await import('three/examples/jsm/loaders/STLLoader.js');
          const geom = await new STLLoader().loadAsync(url);
          const mat = new THREE.MeshStandardMaterial({
            color: 0xcfd4de,
            roughness: 0.45,
            metalness: 0.15,
          });
          rootObj = new THREE.Mesh(geom, mat);
        } else {
          const { GLTFLoader } = await import('three/examples/jsm/loaders/GLTFLoader.js');
          const gltf = await new GLTFLoader().loadAsync(url);
          rootObj = gltf.scene;
        }

        if (disposed || contextLost) {
          disposeObject3D(rootObj);
          return;
        }

        const box = new THREE.Box3().setFromObject(rootObj);
        const center = box.getCenter(new THREE.Vector3());
        const size = box.getSize(new THREE.Vector3());
        const maxDim = Math.max(size.x, size.y, size.z, 0.001);
        const normScale = 2.2 / maxDim;
        rootObj.scale.setScalar(normScale);
        rootObj.position.sub(center.multiplyScalar(normScale));
        scene.add(rootObj);

        // Demand-driven rendering (0% idle CPU/GPU when orbit damping settles)
        let interacting = false;
        let inRenderFrame = false;
        let settleFrames = 0;
        const prevPos = new THREE.Vector3();
        const prevTarget = new THREE.Vector3();

        const renderFrame = () => {
          rafId = 0;
          if (disposed || contextLost) return;
          inRenderFrame = true;
          prevPos.copy(camera.position);
          prevTarget.copy(controls.target);
          controls.update();
          webgl.render(scene, camera);
          inRenderFrame = false;

          const moved =
            prevPos.distanceToSquared(camera.position) > 1e-8 ||
            prevTarget.distanceToSquared(controls.target) > 1e-8;
          if (interacting || moved) {
            settleFrames = 0;
            scheduleRender();
          } else if (settleFrames < 1) {
            settleFrames += 1;
            scheduleRender();
          }
        };

        const scheduleRender = () => {
          if (disposed || contextLost || rafId !== 0) return;
          rafId = requestAnimationFrame(renderFrame);
        };

        controls.addEventListener('start', () => {
          interacting = true;
          settleFrames = 0;
          scheduleRender();
        });
        controls.addEventListener('end', () => {
          interacting = false;
          settleFrames = 0;
          scheduleRender();
        });
        controls.addEventListener('change', () => {
          if (inRenderFrame) return;
          settleFrames = 0;
          scheduleRender();
        });

        const resetCamera = () => {
          camera.position.set(2.4, 1.8, 3.2);
          controls.target.set(0, 0, 0);
          controls.update();
          settleFrames = 0;
          scheduleRender();
        };
        resetFnRef.current = resetCamera;
        resetCamera();

        if (typeof ResizeObserver !== 'undefined') {
          resizeObs = new ResizeObserver(() => {
            if (!container || disposed || contextLost) return;
            const w = Math.max(200, container.clientWidth);
            const h = Math.max(200, container.clientHeight);
            camera.aspect = w / h;
            camera.updateProjectionMatrix();
            webgl.setSize(w, h);
            settleFrames = 0;
            scheduleRender();
          });
          resizeObs.observe(container);
        }

        setStatus('ready');
        scheduleRender();
      } catch (err) {
        cleanupResources();
        if (!disposed) {
          setStatus('error');
          setErrorMsg(err instanceof Error ? err.message : '无法加载 3D 模型');
        }
      }
    };

    void init();

    return () => {
      disposed = true;
      cleanupResources();
    };
  }, [asset.id, formatLabel]);

  return (
    <div
      onClick={(e) => e.stopPropagation()}
      className={[
        'relative w-full h-full max-h-full mx-auto rounded-[var(--win-radius-dialog)] overflow-hidden bg-[#181A20] border border-white/10 shadow-[0_24px_60px_rgba(0,0,0,0.48)]',
        previewMode === 'cinema' ? 'max-w-none' : 'max-w-[1360px]',
      ].join(' ')}
    >
      <div ref={mountRef} className="w-full h-full min-h-[420px]" />

      {status === 'loading' && (
        <div className="absolute inset-0 flex flex-col items-center justify-center gap-2 text-[13px] text-white/75 pointer-events-none">
          <Cube24Regular className="w-6 h-6 text-[var(--accent)] animate-pulse motion-reduce:animate-none" />
          <span>正在加载 3D 场景…</span>
        </div>
      )}

      {status === 'error' && (
        <div className="absolute inset-0 flex flex-col items-center justify-center gap-3 p-6 text-center">
          <Cube24Regular className="w-8 h-8 text-white/55" />
          <div className="text-[16px] font-semibold text-white">{asset.title}</div>
          <p className="text-[12.5px] text-white/70 max-w-[360px] leading-relaxed">
            {errorMsg || `该 3D 格式（${formatLabel}）暂不支持内嵌预览，可使用默认软件打开。`}
          </p>
          <Button
            variant="accent"
            size="sm"
            onClick={() => void getTransport().revealInExplorer(asset.id)}
          >
            <FolderOpen16Regular className="w-4 h-4" />
            在资源管理器中显示
          </Button>
        </div>
      )}

      {status === 'ready' && (
        <div className="absolute top-3.5 right-3.5 flex items-center gap-2">
          <span className="win-acrylic-dark px-2.5 py-1 rounded-[var(--win-radius-control)] text-white/90 text-[11px] font-bold charkle-mono">
            3D · {formatLabel}
          </span>
          <button
            type="button"
            onClick={() => resetFnRef.current?.()}
            className="charkle-pressable win-acrylic-dark px-2.5 py-1 rounded-[var(--win-radius-control)] hover:bg-black/75 text-white inline-flex items-center gap-1.5 text-[11.5px] font-medium cursor-pointer"
          >
            <ArrowCounterclockwise16Regular className="w-3.5 h-3.5" />
            <span>重置视角</span>
          </button>
        </div>
      )}
    </div>
  );
};
