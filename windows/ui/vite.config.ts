import { defineConfig, type Plugin } from 'vitest/config';
import react from '@vitejs/plugin-react';
import tailwindcss from '@tailwindcss/vite';

/**
 * Tauri v2 serves custom URI schemes as `http(s)://<scheme>.localhost` on Windows (WebView2)
 * but as `<scheme>://localhost` on Linux (WebKit2GTK). Rewrite `charkle-media` origins in
 * `transport.ts` during Linux desktop builds while keeping Windows builds and Vitest untouched.
 */
function linuxMediaSchemePlugin(): Plugin {
  const nodeProc = (
    globalThis as {
      process?: { platform?: string; env?: Record<string, string | undefined> };
    }
  ).process;
  return {
    name: 'charkle-linux-media-scheme',
    enforce: 'pre',
    transform(code, id) {
      if (nodeProc?.platform !== 'linux' || nodeProc?.env?.VITEST) {
        return null;
      }
      if (!id.replace(/\\/g, '/').endsWith('/src/api/transport.ts')) {
        return null;
      }
      return code
        .replaceAll('https://charkle-media.localhost', 'charkle-media://localhost')
        .replaceAll('http://charkle-media.localhost', 'charkle-media://localhost');
    },
  };
}

export default defineConfig({
  plugins: [linuxMediaSchemePlugin(), react(), tailwindcss()],
  clearScreen: false,
  server: {
    port: 1420,
    strictPort: true,
    host: '127.0.0.1',
  },
  build: {
    target: 'es2022',
    outDir: 'dist',
    emptyOutDir: true,
    rollupOptions: {
      input: {
        main: 'index.html',
        shelf: 'shelf.html',
        capture: 'capture.html',
      },
    },
  },
  test: {
    environment: 'jsdom',
    globals: true,
    setupFiles: ['./src/test-setup.ts'],
    include: ['src/**/*.test.{ts,tsx}'],
    testTimeout: 20_000,
    maxWorkers: 4,
    minWorkers: 1,
  },
});
