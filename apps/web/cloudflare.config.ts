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
			PUBLIC_API_URL: bindings.text('http://127.0.0.1:8080'),
			PUBLIC_DEFAULT_CHAIN_ID: bindings.text('84532')
		}
	}
});
