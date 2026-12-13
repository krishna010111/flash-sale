import { Injectable } from '@angular/core';

export interface AppConfig {
  apiBase: string;
  cognitoDomain: string;
  cognitoClientId: string;
  redirectUri: string;
}

// Loaded before the app starts (see app.config.ts), so a new lab only needs a new config.json.
@Injectable({ providedIn: 'root' })
export class ConfigService {
  cfg!: AppConfig;
  async load(): Promise<void> {
    const r = await fetch('/config.json', { cache: 'no-store' });
    this.cfg = await r.json();
  }
}
