import { create } from 'zustand';
import { getTransport } from '../api/transport';
import type { OriginalDownloadBatchSnapshot } from '../types/domain';

export interface OriginalDownloadStoreState {
  batches: OriginalDownloadBatchSnapshot[];
  setBatches: (batches: OriginalDownloadBatchSnapshot[]) => void;
  refreshBatches: () => Promise<void>;
  cancelBatch: (batchId: string) => Promise<void>;
  retryBatch: (batchId: string) => Promise<void>;
  dismissBatch: (batchId: string) => Promise<void>;
}

export const useOriginalDownloadStore = create<OriginalDownloadStoreState>((set) => ({
  batches: [],

  setBatches(batches) {
    set({ batches });
  },

  async refreshBatches() {
    try {
      const batches = await getTransport().getOriginalDownloadBatches();
      set({ batches });
    } catch {
      // Ignore if backend is shutting down or mock not initialized
    }
  },

  async cancelBatch(batchId) {
    await getTransport().cancelOriginalDownloadBatch(batchId);
  },

  async retryBatch(batchId) {
    await getTransport().retryOriginalDownloadBatch(batchId);
  },

  async dismissBatch(batchId) {
    await getTransport().dismissOriginalDownloadBatch(batchId);
  },
}));
