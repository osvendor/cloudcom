/** Browser equivalents for the native viewer's window registration/clipboard. */
export async function invoke<T = void>(command: string, _args?: Record<string, unknown> | Uint8Array): Promise<T> {
  if (!['register_session', 'unregister_session', 'register_device', 'update_session_hostname', 'arm_session_end', 'disarm_session_end'].includes(command)) {
    throw new Error('This operation requires the native viewer.');
  }
  // Browser bookkeeping is a no-op; every command that returns data is rejected above.
  return undefined as T;
}
export async function readText(): Promise<string> { return navigator.clipboard.readText(); }
export async function writeText(text: string): Promise<void> { await navigator.clipboard.writeText(text); }

/** Browser lifecycle owns server-confirmed End; there is no native window hook. */
export function getCurrentWebviewWindow() {
  return { listen: async (_event: string, _handler: () => void): Promise<() => void> => () => {} };
}
