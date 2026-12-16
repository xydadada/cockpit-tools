import { useEffect, useState } from 'react';
import { getMfaTimeRemaining } from '../utils/mfaVault';

/** Align the preview with the system clock, including after a suspended WebView resumes. */
export function useMfaSecond(active: boolean): number {
  const [second, setSecond] = useState(() => Math.floor(Date.now() / 1000));
  useEffect(() => {
    if (!active) return;
    let timer: number | undefined;
    const sync = () => {
      window.clearTimeout(timer);
      if (document.visibilityState === 'hidden') return;
      const now = Date.now();
      setSecond(Math.floor(now / 1000));
      timer = window.setTimeout(sync, 1000 - (now % 1000));
    };
    sync();
    document.addEventListener('visibilitychange', sync);
    window.addEventListener('focus', sync);
    window.addEventListener('pageshow', sync);
    return () => {
      document.removeEventListener('visibilitychange', sync);
      window.removeEventListener('focus', sync);
      window.removeEventListener('pageshow', sync);
      window.clearTimeout(timer);
    };
  }, [active]);
  return second;
}

export function useMfaCountdown(active: boolean, secret?: string): number {
  return getMfaTimeRemaining(useMfaSecond(active), secret);
}
