import React, { useCallback, useMemo, useRef, useState } from 'react';
import {
  ArrowLeft16Regular,
  ArrowSwap16Regular,
  ChevronDown12Regular,
} from '@fluentui/react-icons';
import { getTransport } from '../../api/transport';
import {
  Button,
  DropdownMenu,
  MenuItem,
  SegmentedControl,
  formatBytes,
} from '../../design-system';
import {
  cleanVersionTimelineNote,
  formatVersionShortTimestamp,
  resolvePrimaryVersionAsset,
  type AssetRecord,
} from '../../types/domain';

type VisualCompareMode = 'sideBySide' | 'curtain';

export interface VisualVersionCompareProps {
  siblings: AssetRecord[];
  initialBaseId: string;
  initialTargetId: string;
  onExitCompare: () => void;
}

function verNumber(ver: AssetRecord, siblings: readonly AssetRecord[]): number {
  const n = ver.richMetadata?.versionStack?.versionNumber;
  if (n && n >= 1) return n;
  const idx = siblings.findIndex((s) => s.id === ver.id);
  return idx >= 0 ? idx + 1 : 1;
}

function verLabel(ver: AssetRecord, siblings: readonly AssetRecord[], primaryId: string): string {
  const n = verNumber(ver, siblings);
  const meta = ver.richMetadata?.versionStack;
  const desc = cleanVersionTimelineNote(meta?.changeNote, meta?.versionLabel) ?? meta?.editorName?.trim();
  const parts = [`v${n}`];
  if (desc) parts.push(desc);
  if (ver.id === primaryId) parts.push('主版');
  return parts.join(' · ');
}

export const VisualVersionCompare: React.FC<VisualVersionCompareProps> = ({
  siblings,
  initialBaseId,
  initialTargetId,
  onExitCompare,
}) => {
  const transport = getTransport();
  const primary = useMemo(
    () => resolvePrimaryVersionAsset(siblings) ?? siblings[siblings.length - 1]!,
    [siblings],
  );
  const [baseId, setBaseId] = useState(initialBaseId);
  const [targetId, setTargetId] = useState(initialTargetId);
  const [mode, setMode] = useState<VisualCompareMode>('sideBySide');
  const [curtainFraction, setCurtainFraction] = useState(0.5);

  const stageRef = useRef<HTMLDivElement | null>(null);
  const clipLayerRef = useRef<HTMLDivElement | null>(null);
  const dividerRef = useRef<HTMLDivElement | null>(null);

  const baseAsset = useMemo(
    () => siblings.find((s) => s.id === baseId) ?? siblings[0]!,
    [siblings, baseId],
  );
  const targetAsset = useMemo(
    () => siblings.find((s) => s.id === targetId) ?? siblings[siblings.length - 1]!,
    [siblings, targetId],
  );

  const baseSrc = transport.thumbnailUrl(baseAsset.id, 'preview1400');
  const targetSrc = transport.thumbnailUrl(targetAsset.id, 'preview1400');

  const updateCurtainFromClientX = useCallback((clientX: number) => {
    const el = stageRef.current;
    if (!el) return;
    const rect = el.getBoundingClientRect();
    if (rect.width <= 0) return;
    const frac = Math.max(0.02, Math.min(0.98, (clientX - rect.left) / rect.width));
    if (clipLayerRef.current) {
      clipLayerRef.current.style.clipPath = `inset(0 ${((1 - frac) * 100).toFixed(2)}% 0 0)`;
    }
    if (dividerRef.current) {
      dividerRef.current.style.left = `${(frac * 100).toFixed(2)}%`;
    }
    setCurtainFraction(frac);
  }, []);

  return (
    <div
      data-testid="quicklook-visual-version-compare"
      onClick={(e) => e.stopPropagation()}
      className="w-full h-full max-w-[1280px] mx-auto rounded-[var(--win-radius-dialog)] bg-[var(--bg-elevated)] border border-[var(--win-stroke-flyout)] shadow-[0_20px_52px_rgba(0,0,0,0.34)] flex flex-col overflow-hidden"
    >
      <div className="h-[44px] px-4 border-b border-[var(--win-stroke-divider)] flex items-center justify-between gap-2 shrink-0">
        <div className="flex items-center gap-2 min-w-0">
          <Button variant="subtle" size="xs" onClick={onExitCompare}>
            <ArrowLeft16Regular className="w-3.5 h-3.5" />
            <span>返回单图</span>
          </Button>
          <span className="w-px h-3.5 bg-[var(--win-stroke-divider)]" />
          <DropdownMenu
            align="start"
            side="bottom"
            trigger={
              <button
                type="button"
                className="charkle-pressable h-[26px] px-2 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] border border-[var(--win-stroke-control)] inline-flex items-center gap-1 text-[11.5px] font-semibold text-[var(--text-primary)] charkle-tabular cursor-pointer"
              >
                <span>v{verNumber(baseAsset, siblings)}</span>
                <ChevronDown12Regular className="w-3 h-3 text-[var(--text-tertiary)]" />
              </button>
            }
          >
            {siblings.map((ver) => (
              <MenuItem
                key={ver.id}
                disabled={ver.id === targetAsset.id}
                onClick={() => setBaseId(ver.id)}
              >
                {verLabel(ver, siblings, primary.id)}
              </MenuItem>
            ))}
          </DropdownMenu>
          <ArrowSwap16Regular className="w-3.5 h-3.5 text-[var(--text-tertiary)]" />
          <DropdownMenu
            align="start"
            side="bottom"
            trigger={
              <button
                type="button"
                className="charkle-pressable h-[26px] px-2 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] border border-[var(--win-stroke-control)] inline-flex items-center gap-1 text-[11.5px] font-semibold text-[var(--text-primary)] charkle-tabular cursor-pointer"
              >
                <span>v{verNumber(targetAsset, siblings)}</span>
                <ChevronDown12Regular className="w-3 h-3 text-[var(--text-tertiary)]" />
              </button>
            }
          >
            {siblings.map((ver) => (
              <MenuItem
                key={ver.id}
                disabled={ver.id === baseAsset.id}
                onClick={() => setTargetId(ver.id)}
              >
                {verLabel(ver, siblings, primary.id)}
              </MenuItem>
            ))}
          </DropdownMenu>
        </div>

        <SegmentedControl<VisualCompareMode>
          ariaLabel="视觉版本对比模式"
          size="sm"
          value={mode}
          onChange={setMode}
          options={[
            { value: 'sideBySide', label: '并排' },
            { value: 'curtain', label: '卷帘' },
          ]}
        />
      </div>

      {mode === 'sideBySide' ? (
        <div className="flex-1 min-h-0 grid grid-cols-2 divide-x divide-[var(--win-stroke-divider)] bg-[var(--bg-gallery)]">
          {[baseAsset, targetAsset].map((item, idx) => (
            <div key={item.id} className="min-h-0 flex flex-col p-4 gap-2">
              <div className="flex items-center justify-between text-[11.5px] text-[var(--text-secondary)] charkle-tabular">
                <span className="font-semibold text-[var(--text-primary)]">
                  v{verNumber(item, siblings)}
                  {idx === 0 ? ' · 旧版' : ' · 新版'}
                </span>
                <span>
                  {item.pixelWidth > 0 && item.pixelHeight > 0
                    ? `${item.pixelWidth} × ${item.pixelHeight} · `
                    : ''}
                  {formatBytes(item.fileSizeBytes)} · {formatVersionShortTimestamp(item.updatedAt)}
                </span>
              </div>
              <div className="flex-1 min-h-0 rounded-[8px] bg-[var(--bg-elevated)] border border-[var(--win-stroke-card)] flex items-center justify-center overflow-hidden p-3">
                <img
                  src={idx === 0 ? baseSrc : targetSrc}
                  alt={item.title}
                  draggable={false}
                  className="max-w-full max-h-full object-contain select-none"
                />
              </div>
            </div>
          ))}
        </div>
      ) : (
        <div className="flex-1 min-h-0 p-4 bg-[var(--bg-gallery)] flex items-center justify-center">
          <div
            ref={stageRef}
            data-testid="visual-compare-curtain"
            onPointerDown={(e) => {
              e.currentTarget.setPointerCapture?.(e.pointerId);
              updateCurtainFromClientX(e.clientX);
            }}
            onPointerMove={(e) => {
              if (e.buttons !== 1) return;
              updateCurtainFromClientX(e.clientX);
            }}
            className="relative w-full h-full rounded-[8px] bg-[var(--bg-elevated)] border border-[var(--win-stroke-card)] overflow-hidden select-none cursor-ew-resize"
          >
            <img
              src={targetSrc}
              alt={targetAsset.title}
              draggable={false}
              className="absolute inset-0 w-full h-full object-contain p-3 pointer-events-none"
            />
            <div
              ref={clipLayerRef}
              style={{ clipPath: `inset(0 ${((1 - curtainFraction) * 100).toFixed(2)}% 0 0)` }}
              className="absolute inset-0 pointer-events-none"
            >
              <img
                src={baseSrc}
                alt={baseAsset.title}
                draggable={false}
                className="w-full h-full object-contain p-3"
              />
            </div>
            <div
              ref={dividerRef}
              style={{ left: `${(curtainFraction * 100).toFixed(2)}%` }}
              className="absolute top-0 bottom-0 w-[2px] -ml-px bg-[var(--accent)] pointer-events-none"
            />
            <span className="absolute top-3 left-3 px-2 py-0.5 rounded-[var(--win-radius-control)] bg-black/65 text-white text-[11px] font-semibold charkle-tabular pointer-events-none">
              v{verNumber(baseAsset, siblings)}
            </span>
            <span className="absolute top-3 right-3 px-2 py-0.5 rounded-[var(--win-radius-control)] bg-black/65 text-white text-[11px] font-semibold charkle-tabular pointer-events-none">
              v{verNumber(targetAsset, siblings)}
            </span>
          </div>
        </div>
      )}
    </div>
  );
};
