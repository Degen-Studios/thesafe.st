// apps/web/cloudflare.config.ts
import { bindings, defineConfig } from 'cf/config';

export default defineConfig({
	worker: {
		name: 'thesafest-web',
		compatibilityDate: '2026-12-25',
		domains: ['thesafe.st', 'www.thesafe.st'],
		workersDev: false,
		observability: {
			enabled: true
		},
		env: {
			PUBLIC_API_URL: bindings.text('https://api.thesafe.st'),
			PUBLIC_DEFAULT_CHAIN_ID: bindings.text('84532')
		}
	}
});
