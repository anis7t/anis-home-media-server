import { createContext, useContext } from 'react';

export interface Account {
  readonly authenticated: boolean;
  readonly email: string | null;
  readonly name: string | null;
  readonly picture: string | null;
  readonly role: string | null;
  readonly oauthConfigured: boolean;
}

export interface AuthState extends Account {
  readonly loading: boolean;
  readonly refresh: () => Promise<void>;
  /** True once the server has refused an API call with 401. */
  readonly locked: boolean;
  readonly signIn: () => void;
  readonly signOut: () => void;
  readonly openPinSignIn: () => void;
}

export const AuthContext = createContext<AuthState | null>(null);

export function useOptionalAuth(): AuthState | null {
  return useContext(AuthContext);
}

export function useAuth(): AuthState {
  const context = useOptionalAuth();
  if (!context) throw new Error('useAuth must be used inside <AuthProvider>');
  return context;
}
