import { useCallback, useEffect, useMemo, useState } from 'react';
import type { ReactNode } from 'react';

import { fetchMe } from '../lib/api/account';
import { AUTH_LOCKED_EVENT } from './authEvents';
import { AuthContext, type Account, type AuthState } from './authContext';
import AdminPinSignInModal from '../components/AdminPinSignInModal';

const UNKNOWN: Account = {
  authenticated: false,
  email: null,
  name: null,
  picture: null,
  role: null,
  oauthConfigured: true,
};

async function loadAccount(): Promise<Account> {
  try {
    const body = await fetchMe();
    // Normalise undefined -> null so the shape matches Account exactly;
    // otherwise the state type lies about what the server sends.
    return {
      authenticated: body.authenticated,
      email: body.email ?? null,
      name: body.name ?? null,
      picture: body.picture ?? null,
      role: body.role ?? null,
      oauthConfigured: body.oauth_configured ?? true,
    };
  } catch {
    return UNKNOWN;
  }
}

export function AuthProvider({ children }: { children: ReactNode }) {
  const [account, setAccount] = useState<Account>(UNKNOWN);
  const [loading, setLoading] = useState(true);
  const [locked, setLocked] = useState(false);
  const [pinModalOpen, setPinModalOpen] = useState(false);

  const refresh = useCallback(async () => {
    const next = await loadAccount();
    setAccount(next);
    setLoading(false);
  }, []);

  useEffect(() => {
    let active = true;
    void loadAccount().then((next) => {
      if (!active) return;
      setAccount(next);
      setLoading(false);
    });
    return () => {
      active = false;
    };
  }, []);

  useEffect(() => {
    const onLocked = () => setLocked(true);
    window.addEventListener(AUTH_LOCKED_EVENT, onLocked);
    return () => window.removeEventListener(AUTH_LOCKED_EVENT, onLocked);
  }, []);

  const openPinSignIn = useCallback(() => {
    setPinModalOpen(true);
  }, []);

  /*
   * A top-level navigation, not fetch: the Google redirect must be a real
   * browser navigation so the session cookie is set on this origin.
   */
  const signIn = useCallback(() => {
    if (!account.oauthConfigured) {
      setPinModalOpen(true);
      return;
    }
    window.location.assign('/auth/google?next=' + encodeURIComponent(window.location.pathname));
  }, [account.oauthConfigured]);

  const signOut = useCallback(() => {
    if (typeof sessionStorage !== 'undefined') {
      sessionStorage.removeItem('ms_admin_pin');
      sessionStorage.removeItem('ms_admin_unlocked');
      sessionStorage.removeItem('ms_admin_manual_lock');
    }
    window.location.assign('/auth/logout');
  }, []);

  const value = useMemo<AuthState>(
    () => ({ ...account, loading, locked, refresh, signIn, signOut, openPinSignIn }),
    [account, loading, locked, refresh, signIn, signOut, openPinSignIn],
  );

  return (
    <AuthContext.Provider value={value}>
      {children}
      <AdminPinSignInModal
        isOpen={pinModalOpen}
        onClose={() => setPinModalOpen(false)}
        onSuccess={refresh}
        oauthConfigured={account.oauthConfigured}
      />
    </AuthContext.Provider>
  );
}
