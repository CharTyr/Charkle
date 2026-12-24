// Keep the coordinator independent of the library store, which subscribes to it at startup.
let guard: ((resume: () => void) => boolean) | undefined;

export function setBoardLeaveGuard(handler: NonNullable<typeof guard>) {
  guard = handler;
}

export function interceptBoardLeave(resume: () => void) {
  return guard?.(resume) ?? false;
}
