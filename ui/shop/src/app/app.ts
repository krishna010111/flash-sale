import { Component, inject } from '@angular/core';
import { RouterLink, RouterOutlet } from '@angular/router';
import { AuthService } from './auth.service';

@Component({
  selector: 'app-root',
  imports: [RouterOutlet, RouterLink],
  template: `
    <header>
      <a routerLink="/" class="brand">Flash Shop</a>
      <nav>
        @if (auth.user(); as u) {
          <a routerLink="/orders">My orders</a>
          <a routerLink="/profile">Hi, {{ u.name ?? u.email }}</a>
          <button (click)="auth.logout()">Sign out</button>
        } @else {
          <a routerLink="/login">Sign in</a>
        }
      </nav>
    </header>
    <main><router-outlet /></main>
  `,
  styles: `header { display: flex; justify-content: space-between; padding: 12px 24px; border-bottom: 1px solid #ddd; }
           nav { display: flex; gap: 16px; align-items: center; } main { padding: 24px; max-width: 960px; margin: auto; }`,
})
export class App {
  auth = inject(AuthService);
}
