// apps/web/tests/unit/whitepaper.test.ts
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

import { AUDIT_BUNDLE_META } from '../../src/lib/whitepaper/auditMeta.ts';
import {
	isSafeUrl,
	parseInline,
	parseWhitepaperMarkdown,
	type BlockNode,
	type InlineToken
} from '../../src/lib/whitepaper/markdown.ts';

const HERE = dirname(fileURLToPath(import.meta.url));
const WHITEPAPER_PATH = resolve(HERE, '../../../../docs/WHITEPAPER.md');
const WHITEPAPER_MD = readFileSync(WHITEPAPER_PATH, 'utf8');
const GENESIS_PATH = resolve(HERE, '../../../../docs/GENESIS_TOKEN_CHARTER.md');
const GENESIS_MD = readFileSync(GENESIS_PATH, 'utf8');
const AUDIT_SCOPE_PATH = resolve(HERE, '../../../../docs/AUDIT_SCOPE.md');
const AUDIT_SCOPE_MD = readFileSync(AUDIT_SCOPE_PATH, 'utf8');
const AUDIT_TARBALL_PATH = resolve(HERE, '../../static', AUDIT_BUNDLE_META.downloadPath.slice(1));

function collectTokens(tokens: InlineToken[], out: InlineToken[] = []): InlineToken[] {
	for (const token of tokens) {
		out.push(token);
		if (token.kind === 'bold' || token.kind === 'italic' || token.kind === 'link') {
			collectTokens(token.kind === 'link' ? token.text : token.children, out);
		}
	}
	return out;
}

test('parses canonical docs/WHITEPAPER.md completely with all 11 sections, tables, code, and checklists', () => {
	const doc = parseWhitepaperMarkdown(WHITEPAPER_MD);

	assert.equal(doc.title, 'TheSafe.st: SafeSuperToken Whitepaper');
	assert.equal(doc.subtitle, 'TheSafest Product Whitepaper');
	assert.equal(doc.meta.length, 4);
	assert.deepEqual(
		doc.meta.map((m) => m.key),
		['Status', 'Sources merged', 'Audience', 'Authority']
	);

	// All 11 top-level numbered sections exist and map cleanly
	for (let n = 1; n <= 11; n++) {
		assert.ok(doc.sections.has(String(n)), `expected section §${n} in section index`);
	}
	for (const key of ['1.1', '2.5', '3.1', '4.5', '4.8', '4.9', '6.2', '8.0', '8.7', '9.2']) {
		assert.ok(doc.sections.has(key), `expected subsection §${key} in section index`);
	}

	// TOC slugs match heading blocks 1:1
	const headingSlugs = new Set(
		doc.blocks.filter((b): b is Extract<BlockNode, { kind: 'heading' }> => b.kind === 'heading').map((b) => b.slug)
	);
	for (const entry of doc.toc) {
		assert.ok(headingSlugs.has(entry.slug), `TOC slug ${entry.slug} missing from body headings`);
	}

	// Tables, Solidity code fence, task checklist, and nested lists are all parsed
	const tables = doc.blocks.filter((b) => b.kind === 'table');
	assert.ok(tables.length >= 12, `expected >= 12 GFM tables, found ${tables.length}`);

	const codeBlocks = doc.blocks.filter(
		(b): b is Extract<BlockNode, { kind: 'code' }> => b.kind === 'code'
	);
	assert.equal(codeBlocks.length, 1);
	assert.equal(codeBlocks[0].lang, 'solidity');
	assert.match(codeBlocks[0].code, /function addLiquidity/);

	const lists = doc.blocks.filter(
		(b): b is Extract<BlockNode, { kind: 'list' }> => b.kind === 'list'
	);
	const taskLists = lists.filter((l) => l.items.every((item) => item.kind === 'task'));
	assert.equal(taskLists.length, 1);
	assert.equal(taskLists[0].items.length, 10);

	const nestedLists = lists.filter((l) => l.items.some((item) => item.children.length > 0));
	assert.ok(nestedLists.length >= 2, 'expected nested lists in §8.0 and §8.7');

	// Verify §11 cross-reference inside Status metadata resolves to section 11 slug
	const statusTokens = collectTokens(doc.meta[0].value);
	const sec11Ref = statusTokens.find((t) => t.kind === 'xref' && t.target === '11');
	assert.ok(sec11Ref && sec11Ref.kind === 'xref' && sec11Ref.slug === doc.sections.get('11'));

	// Confirm zero external Google Docs links anywhere in the canonical whitepaper
	assert.doesNotMatch(WHITEPAPER_MD, /docs\.google\.com/i);
	assert.ok(doc.wordCount > 5000);
	assert.ok(doc.readingMinutes >= 20);
});

test('inline parser rejects unsafe URL schemes, preserves raw HTML as text, and trims bare URL punctuation', () => {
	assert.equal(isSafeUrl('https://thesafe.st/whitepaper'), true);
	assert.equal(isSafeUrl('/launch'), true);
	assert.equal(isSafeUrl('#section-1'), true);
	assert.equal(isSafeUrl('javascript:alert(1)'), false);
	assert.equal(isSafeUrl('data:text/html,<script>alert(1)</script>'), false);
	assert.equal(isSafeUrl('//evil.example/phish'), false);

	const xssTokens = parseInline(
		'<script>alert(1)</script> [click](javascript:alert(1)) [ok](https://thesafe.st) (https://rpc.mainnet.chain.robinhood.com, chain=4663)',
		() => null
	);

	// No javascript: link emitted
	const links = xssTokens.filter((t): t is Extract<InlineToken, { kind: 'link' }> => t.kind === 'link');
	assert.deepEqual(
		links.map((l) => l.url),
		['https://thesafe.st', 'https://rpc.mainnet.chain.robinhood.com']
	);

	// Raw HTML tag remains a harmless literal text token
	assert.equal(xssTokens[0].kind, 'text');
	if (xssTokens[0].kind === 'text') {
		assert.match(xssTokens[0].text, /<script>alert\(1\)<\/script>/);
	}
});

test('duplicate headings get consistent deduplicated slugs across section index and TOC', () => {
	const md = [
		'# Spec',
		'',
		'## 1. Overview',
		'See §2.',
		'',
		'### Notes',
		'First notes.',
		'',
		'## 2. Details',
		'',
		'### Notes',
		'Second notes.'
	].join('\n');

	const doc = parseWhitepaperMarkdown(md);
	const noteSlugs = doc.toc.filter((e) => e.label === 'Notes').map((e) => e.slug);
	assert.deepEqual(noteSlugs, ['notes', 'notes-2']);
});

test('parses canonical docs/GENESIS_TOKEN_CHARTER.md with all 7 articles, tables, and compliance notice', () => {
	const doc = parseWhitepaperMarkdown(GENESIS_MD);

	assert.match(doc.title, /Genesis Platform Community Token Charter/i);
	const h2Labels = doc.toc.filter((e) => e.level === 2).map((e) => e.label);
	for (const article of [
		'Article I:',
		'Article II:',
		'Article III:',
		'Article IV:',
		'Article V:',
		'Article VI:',
		'Article VII:'
	]) {
		assert.ok(
			h2Labels.some((label) => label.startsWith(article)),
			`expected ${article} heading in Genesis charter`
		);
	}

	const tables = doc.blocks.filter((b) => b.kind === 'table');
	assert.equal(tables.length, 2, 'expected governance scope and pre-launch checklist tables');
	assert.match(GENESIS_MD, /\$SAFEST/);
	assert.match(GENESIS_MD, /0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D/);
	assert.match(GENESIS_MD, /147402688/);
	assert.match(GENESIS_MD, /Standard.*3 ETH.*12 ETH/);
	assert.match(GENESIS_MD, /0xB789835b1346554b9704BB82a1AeB013FA67AAE7/);
	assert.match(GENESIS_MD, /0 ETH.*Pure fair launch/i);
	assert.match(GENESIS_MD, /never risk-free/i);
	assert.doesNotMatch(GENESIS_MD, /docs\.google\.com/i);
});

test('parses docs/AUDIT_SCOPE.md and verifies public review tarball matches AUDIT_BUNDLE_META SHA-256', () => {
	const doc = parseWhitepaperMarkdown(AUDIT_SCOPE_MD);

	assert.match(doc.title, /Security Audit Scope/i);
	for (let n = 1; n <= 8; n++) {
		assert.ok(doc.sections.has(String(n)), `expected section ${n} in docs/AUDIT_SCOPE.md`);
	}

	const tables = doc.blocks.filter((b) => b.kind === 'table');
	assert.ok(tables.length >= 4, `expected >= 4 tables in AUDIT_SCOPE.md, got ${tables.length}`);
	const codeBlocks = doc.blocks.filter(
		(b): b is Extract<BlockNode, { kind: 'code' }> => b.kind === 'code'
	);
	assert.ok(codeBlocks.length >= 2, 'expected shell reproduction code blocks in AUDIT_SCOPE.md');
	assert.match(AUDIT_SCOPE_MD, /never risk-free/i);
	assert.doesNotMatch(AUDIT_SCOPE_MD, /docs\.google\.com/i);

	// Verify static download artifact exists and matches published SHA-256 and byte length
	const tarball = readFileSync(AUDIT_TARBALL_PATH);
	const actualSha = createHash('sha256').update(tarball).digest('hex');
	assert.equal(tarball.byteLength, AUDIT_BUNDLE_META.bytes);
	assert.equal(actualSha, AUDIT_BUNDLE_META.sha256);
});

test('bundle meta and disclosure surfaces point at GitHub Private Vulnerability Reporting, never GitLab', () => {
	const ADVISORY_URL = 'https://github.com/Degen-Studios/thesafe.st/security/advisories/new';

	assert.equal(AUDIT_BUNDLE_META.repoUrl, 'https://github.com/Degen-Studios/thesafe.st');
	assert.equal(AUDIT_BUNDLE_META.disclosureUrl, ADVISORY_URL);

	assert.ok(AUDIT_SCOPE_MD.includes(ADVISORY_URL));
	assert.doesNotMatch(AUDIT_SCOPE_MD, /gitlab\.com/i);

	const SECURITY_TXT_PATH = resolve(HERE, '../../static/.well-known/security.txt');
	const SECURITY_TXT = readFileSync(SECURITY_TXT_PATH, 'utf8');
	assert.ok(SECURITY_TXT.includes(ADVISORY_URL));
	assert.doesNotMatch(SECURITY_TXT, /gitlab\.com/i);
});
