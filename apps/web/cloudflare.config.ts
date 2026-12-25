// apps/web/cloudflare.config.ts
import { bindings, defineConfig } from 'cf/config';

export default defineConfig({
	worker: {
		name: 'thesafest-web',
		compatibilityDate: '2026-12-25',
		observability: {
			enabled: true
		},
		env: {
			PUBLIC_API_URL: bindings.text('https://thesafest-api.fly.dev'),
			PUBLIC_DEFAULT_CHAIN_ID: bindings.text('84532')
		}
	}
});
