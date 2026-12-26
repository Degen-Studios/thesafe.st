// apps/web/src/lib/whitepaper/genesis.ts
/// <reference types="vite/client" />
import rawGenesisCharter from '../../../../../docs/GENESIS_TOKEN_CHARTER.md?raw';
import { parseWhitepaperMarkdown, type WhitepaperDoc } from './markdown.ts';

const webReadyCharter = rawGenesisCharter
	.replaceAll('(WHITEPAPER.md)', '(/whitepaper)')
	.replaceAll(
		'(MAINNET_RUNBOOK.md)',
		'(https://gitlab.com/degen-studios/thesafe.st/safe.st/-/blob/main/docs/MAINNET_RUNBOOK.md)'
	);

export const GENESIS_CHARTER_DOC: WhitepaperDoc = parseWhitepaperMarkdown(webReadyCharter);
