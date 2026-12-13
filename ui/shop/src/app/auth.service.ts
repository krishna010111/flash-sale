import { Injectable, computed, inject, signal } from '@angular/core';
import { HttpClient } from '@angular/common/http';
import { firstValueFrom } from 'rxjs';
import { ConfigService } from './config';

export interface Tokens { access_token: string; id_token: string; expires_in: number; }
export interface User {
  sub: string; email?: string; name?: string; tenant?: string;
  groups: string[]; issuer: string; expires: Date;
}

// Decode a JWT payload for DISPLAY. No signature check: never authorize on this in the browser.
function claims(jwt: string): Record<string, any> {
  const p = jwt.split('.')[1].replace(/-/g, '+').replace(/_/g, '/');
  return JSON.parse(atob(p + '='.repeat((4 - (p.length % 4)) % 4)));
}
const b64url = (b: ArrayBuffer | Uint8Array) =>
  btoa(String.fromCharCode(...new Uint8Array(b))).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');

@Injectable({ providedIn: 'root' })
export class AuthService {
  private http = inject(HttpClient);
  private config = inject(ConfigService);
  private tokens = signal<Tokens | null>(null);   // memory only: a reload signs you out

  /** For the API, via the interceptor. */
  readonly accessToken = computed(() => this.tokens()?.access_token ?? null);

  /** For this page: who is signed in, read from the ID token. */
  readonly user = computed<User | null>(() => {
    const t = this.tokens();
    if (!t) return null;
    const c = claims(t.id_token);
    const groups: string[] = c['cognito:groups'] ?? [];
    return {
      sub: c['sub'],
      email: c['email'],
      name: c['name'] ?? c['cognito:username'],
      tenant: c['tenant'] ?? groups.find(g => g.startsWith('tenant-'))?.slice(7),
      groups,
      issuer: c['iss'],
      expires: new Date(c['exp'] * 1000),
    };
  });

  // ---- shop accounts (order-api) ----
  async login(email: string, password: string): Promise<void> {
    const api = this.config.cfg.apiBase;
    this.tokens.set(await firstValueFrom(this.http.post<Tokens>(`${api}/auth/login`, { email, password })));
  }

  async register(email: string, password: string): Promise<void> {
    // /auth/register answers with tokens, so the new user is signed in without a second bcrypt check.
    this.tokens.set(await firstValueFrom(
      this.http.post<Tokens>(`${this.config.cfg.apiBase}/auth/register`, { email, password })));
  }

  // ---- staff (Cognito hosted UI, authorization code + PKCE) ----
  async loginWithCognito(): Promise<void> {
    const { cognitoDomain, cognitoClientId, redirectUri } = this.config.cfg;
    const verifier = b64url(crypto.getRandomValues(new Uint8Array(48)));
    const state = b64url(crypto.getRandomValues(new Uint8Array(16)));
    sessionStorage.setItem('pkce', JSON.stringify({ verifier, state }));
    const challenge = b64url(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(verifier)));
    location.assign(`${cognitoDomain}/oauth2/authorize?` + new URLSearchParams({
      response_type: 'code', client_id: cognitoClientId, redirect_uri: redirectUri,
      scope: 'openid email profile', code_challenge_method: 'S256', code_challenge: challenge, state,
    }));
  }

  async completeCognitoLogin(code: string, state: string): Promise<void> {
    const saved = JSON.parse(sessionStorage.getItem('pkce') ?? '{}');
    sessionStorage.removeItem('pkce');
    if (state !== saved.state) throw new Error('State mismatch: ignoring this sign-in');
    const { cognitoDomain, cognitoClientId, redirectUri } = this.config.cfg;
    const r = await fetch(`${cognitoDomain}/oauth2/token`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({
        grant_type: 'authorization_code', client_id: cognitoClientId,
        code, redirect_uri: redirectUri, code_verifier: saved.verifier,
      }),
    });
    if (!r.ok) throw new Error(await r.text());
    this.tokens.set(await r.json());
  }

  logout(): void {
    this.tokens.set(null);
  }
}
