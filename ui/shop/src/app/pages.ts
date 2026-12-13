import { Component, inject, signal } from '@angular/core';
import { CurrencyPipe, DatePipe } from '@angular/common';
import { FormsModule } from '@angular/forms';
import { HttpClient } from '@angular/common/http';
import { Router } from '@angular/router';
import { AuthService } from './auth.service';
import { ConfigService } from './config';

interface Product { id: number; name: string; priceCents: number; stock: number; }
interface Order { id: number; productId: number; qty: number; status: string; createdAt: string; }

@Component({
  selector: 'app-products',
  imports: [CurrencyPipe],
  template: `
    <h2>Flash sale</h2>
    @if (message()) { <p><b>{{ message() }}</b></p> }
    <table>
      @for (p of products(); track p.id) {
        <tr>
          <td>{{ p.name }}</td>
          <td>{{ p.priceCents / 100 | currency: 'INR' }}</td>
          <td>{{ p.stock }} left</td>
          <td><button (click)="buy(p.id)" [disabled]="!auth.user() || p.stock === 0">Buy</button></td>
        </tr>
      }
    </table>
  `,
})
export class ProductsPage {
  auth = inject(AuthService);
  private http = inject(HttpClient);
  private api = inject(ConfigService).cfg.apiBase;
  products = signal<Product[]>([]);
  message = signal('');

  constructor() { this.load(); }

  private load(): void {
    this.http.get<Product[]>(`${this.api}/products?limit=50`).subscribe(p => this.products.set(p));
  }

  buy(productId: number): void {
    this.http.post(`${this.api}/orders`, { productId, qty: 1 }).subscribe({
      next: () => { this.message.set('Order confirmed'); this.load(); },
      error: e => this.message.set(
        e.status === 409 ? 'Sold out' :
        e.status === 429 ? 'Too many requests: slow down' :
        e.status === 401 ? 'Session expired: sign in again' : `Order failed (${e.status})`),
    });
  }
}

@Component({
  selector: 'app-login',
  imports: [FormsModule],
  template: `
    <h2>Sign in</h2>
    <form (ngSubmit)="signIn()">
      <input name="email" [(ngModel)]="email" placeholder="email" required>
      <input name="password" [(ngModel)]="password" type="password" placeholder="password" required>
      <button type="submit">Sign in</button>
      <button type="button" (click)="register()">Register</button>
    </form>
    @if (error()) { <p style="color: crimson">{{ error() }}</p> }
    <p>Staff? <button (click)="auth.loginWithCognito()">Sign in with Cognito (MFA)</button>
      <small>(works from http://localhost:8000 only)</small></p>
  `,
})
export class LoginPage {
  auth = inject(AuthService);
  private router = inject(Router);
  email = 'user777@load.test';      // a seeded user; password below
  password = 'loadtest123!';
  error = signal('');

  signIn() { return this.run(() => this.auth.login(this.email, this.password)); }
  register() { return this.run(() => this.auth.register(this.email, this.password)); }

  private async run(action: () => Promise<void>): Promise<void> {
    try {
      await action();
      await this.router.navigateByUrl('/');
    } catch (e: any) {
      this.error.set(e?.status === 401 ? 'Wrong email or password' :
                     e?.status === 409 ? 'That email is already registered' : 'Sign-in failed');
    }
  }
}

@Component({ selector: 'app-callback', template: `<p>{{ status() }}</p>` })
export class CallbackPage {
  status = signal('Signing you in...');
  constructor() {
    const auth = inject(AuthService);
    const router = inject(Router);
    const q = new URLSearchParams(location.search);
    const code = q.get('code');
    const state = q.get('state');
    if (!code || !state) {
      this.status.set(`Cognito refused the sign-in: ${q.get('error_description') ?? q.get('error') ?? 'no code'}`);
      return;
    }
    auth.completeCognitoLogin(code, state)
      .then(() => router.navigateByUrl('/profile'))
      .catch(e => this.status.set(String(e)));
  }
}

@Component({
  selector: 'app-orders',
  imports: [DatePipe],
  template: `
    <h2>My orders</h2>
    <ul>
      @for (o of orders(); track o.id) {
        <li>#{{ o.id }}: product {{ o.productId }} x {{ o.qty }}, {{ o.status }}, {{ o.createdAt | date: 'short' }}</li>
      } @empty {
        <li>No orders yet.</li>
      }
    </ul>
  `,
})
export class OrdersPage {
  orders = signal<Order[]>([]);
  constructor() {
    const api = inject(ConfigService).cfg.apiBase;
    inject(HttpClient).get<Order[]>(`${api}/orders/me`).subscribe(o => this.orders.set(o));
  }
}

@Component({
  selector: 'app-profile',
  imports: [DatePipe],
  template: `
    @if (auth.user(); as u) {
      <h2>{{ u.name ?? u.email }}</h2>
      <table>
        <tr><th>Email</th><td>{{ u.email ?? '-' }}</td></tr>
        <tr><th>User ID (sub)</th><td>{{ u.sub }}</td></tr>
        <tr><th>Tenant</th><td>{{ u.tenant ?? '-' }}</td></tr>
        <tr><th>Groups</th><td>{{ u.groups.length ? u.groups.join(', ') : '-' }}</td></tr>
        <tr><th>Signed in with</th><td>{{ u.issuer.includes('cognito-idp') ? 'Cognito (staff)' : 'Shop account' }}</td></tr>
        <tr><th>Session ends</th><td>{{ u.expires | date: 'shortTime' }}</td></tr>
      </table>
      <p><small>Read from your ID token, in this browser. The API never receives this token.</small></p>
    }
  `,
})
export class ProfilePage {
  auth = inject(AuthService);
}
