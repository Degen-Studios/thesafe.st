// apps/web/src/lib/whitepaper/audit.ts
/// <reference types="vite/client" />
import rawAuditScope from '../../../../../docs/AUDIT_SCOPE.md?raw';
import { AUDIT_BUNDLE_META } from './auditMeta.ts';
import { parseWhitepaperMarkdown, type WhitepaperDoc } from './markdown.ts';

const webReadyAuditScope = rawAuditScope
	.replaceAll('(GENESIS_TOKEN_CHARTER.md)', '(/genesis)')
	.replaceAll('(WHITEPAPER.md)', '(/whitepaper)');

export const AUDIT_SCOPE_DOC: WhitepaperDoc = parseWhitepaperMarkdown(webReadyAuditScope);
export { AUDIT_BUNDLE_META };
