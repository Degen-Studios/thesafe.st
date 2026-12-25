// apps/web/src/lib/whitepaper/content.ts
/// <reference types="vite/client" />
import rawWhitepaper from '../../../../../docs/WHITEPAPER.md?raw';
import { parseWhitepaperMarkdown, type WhitepaperDoc } from './markdown.ts';

export const WHITEPAPER_DOC: WhitepaperDoc = parseWhitepaperMarkdown(rawWhitepaper);
