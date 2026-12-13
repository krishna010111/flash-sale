import { HttpInterceptorFn } from '@angular/common/http';
import { inject } from '@angular/core';
import { AuthService } from './auth.service';
import { ConfigService } from './config';

// Attach the ACCESS token, and only to our API. The ID token never leaves the page,
// and no token goes to any other host.
export const authInterceptor: HttpInterceptorFn = (req, next) => {
  const token = inject(AuthService).accessToken();
  const api = inject(ConfigService).cfg.apiBase;
  return token && req.url.startsWith(api)
    ? next(req.clone({ setHeaders: { Authorization: `Bearer ${token}` } }))
    : next(req);
};
