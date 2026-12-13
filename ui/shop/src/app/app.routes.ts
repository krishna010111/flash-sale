import { inject } from '@angular/core';
import { CanActivateFn, Router, Routes } from '@angular/router';
import { AuthService } from './auth.service';
import { CallbackPage, LoginPage, OrdersPage, ProductsPage, ProfilePage } from './pages';

const signedIn: CanActivateFn = () =>
  !!inject(AuthService).user() || inject(Router).parseUrl('/login');

export const routes: Routes = [
  { path: '', component: ProductsPage },
  { path: 'login', component: LoginPage },
  { path: 'callback', component: CallbackPage },
  { path: 'orders', component: OrdersPage, canActivate: [signedIn] },
  { path: 'profile', component: ProfilePage, canActivate: [signedIn] },
  { path: '**', redirectTo: '' },
];
