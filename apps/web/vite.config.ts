// apps/web/vite.config.ts
import adapter from '@sveltejs/adapter-cloudflare';
import { sveltekit } from '@sveltejs/kit/vite';
import tailwindcss from '@tailwindcss/vite';
import { defineConfig } from 'vite';

export default defineConfig({
	envPrefix: ['VITE_', 'PUBLIC_'],
	plugins: [
		tailwindcss(),
		sveltekit({
			adapter: adapter({
				persistState: true,
				remoteBindings: false,
				worker: true
			})
		})
	],
	server: {
		fs: {
			allow: ['../../packages/contracts', '../../docs']
		}
	}
});
