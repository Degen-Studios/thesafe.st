// apps/web/src/lib/whitepaper/markdown.ts
// Zero-dependency, pure-function Markdown AST parser for TheSafe.st technical whitepaper.
// Produces structured data rendered via Svelte templates (never emits raw HTML strings).

export type InlineToken =
	| { kind: 'text'; text: string }
	| { kind: 'bold'; children: InlineToken[] }
	| { kind: 'italic'; children: InlineToken[] }
	| { kind: 'code'; text: string }
	| { kind: 'link'; text: InlineToken[]; url: string; external: boolean }
	| { kind: 'xref'; label: string; target: string; slug: string | null };

export interface ListItem {
	kind: 'bullet' | 'ordered' | 'task';
	checked?: boolean;
	text: InlineToken[];
	children: ListItem[];
}

export type CellAlign = 'left' | 'center' | 'right' | null;

export type BlockNode =
	| {
			kind: 'heading';
			level: 2 | 3 | 4;
			sectionKey: string | null;
			slug: string;
			plainText: string;
			text: InlineToken[];
	  }
	| { kind: 'paragraph'; text: InlineToken[] }
	| { kind: 'table'; header: InlineToken[][]; align: CellAlign[]; rows: InlineToken[][][] }
	| { kind: 'code'; lang: string | null; code: string }
	| { kind: 'list'; ordered: boolean; items: ListItem[] }
	| { kind: 'quote'; blocks: BlockNode[] }
	| { kind: 'hr' };

export interface MetaField {
	key: string;
	value: InlineToken[];
	plainValue: string;
}

export interface TocEntry {
	level: 2 | 3;
	slug: string;
	sectionKey: string | null;
	label: string;
}

export interface WhitepaperDoc {
	title: string;
	subtitle: string | null;
	meta: MetaField[];
	toc: TocEntry[];
	blocks: BlockNode[];
	sections: ReadonlyMap<string, string>;
	wordCount: number;
	readingMinutes: number;
}

const FENCE_RE = /^(\s{0,3})(`{3,}|~{3,})\s*([^\s`]*)/;
const HEADING_RE = /^(#{1,4})\s+(.*\S)\s*$/;
const SECTION_RE = /^(\d+(?:\.\d+)*)(?:\.|\s)/;
const META_RE = /^\*\*([^*:]+?):\*\*\s*(\S.*)$/;
const SUBTITLE_RE = /^\*\*([^*:]+)\*\*$/;
const SEP_RE = /^\s*\|?(\s*:?-{2,}:?\s*\|)*\s*:?-{2,}:?\s*\|?\s*$/;
const ITEM_RE = /^([-*+]|\d{1,9}\.)\s+(.*\S)\s*$/;
const TASK_RE = /^\[([ xX])\]\s+(.*\S)\s*$/;
const HR_RE = /^(-{3,}|\*{3,})$/;
const BARE_URL_RE = /^https?:\/\/[^\s<>()[\]{}"']+/;

type XrefResolver = (sectionKey: string) => string | null;

const indentOf = (line: string): number => line.length - line.trimStart().length;
const isBlank = (line: string): boolean => line.trim() === '';

export function stripInlineSyntax(raw: string): string {
	return raw
		.replace(/`([^`]+)`/g, '$1')
		.replace(/\*\*((?:(?!\*\*).)+)\*\*/g, '$1')
		.replace(/\*([^*\n]+)\*/g, '$1')
		.replace(/\[([^\]]+)\]\([^)]+\)/g, '$1')
		.trim();
}

export function slugifyHeading(raw: string): string {
	return stripInlineSyntax(raw)
		.toLowerCase()
		.replace(/[^a-z0-9]+/g, '-')
		.replace(/^-+|-+$/g, '');
}

export function isSafeUrl(url: string): boolean {
	if (!url || /[\s<>"'`]/.test(url)) return false;
	if (/^https?:\/\//i.test(url)) return true;
	if (/^\/(?!\/)[^:]*$/.test(url)) return true;
	if (/^#[a-zA-Z0-9_-]+$/.test(url)) return true;
	if (/^\.\.?\/[^:]*$/.test(url)) return true;
	return false;
}

export function parseInline(src: string, resolveXref: XrefResolver): InlineToken[] {
	const out: InlineToken[] = [];
	const pushText = (value: string): void => {
		if (!value) return;
		const last = out[out.length - 1];
		if (last && last.kind === 'text') {
			last.text += value;
		} else {
			out.push({ kind: 'text', text: value });
		}
	};

	let i = 0;
	while (i < src.length) {
		const rest = src.slice(i);
		let match: RegExpMatchArray | null = null;

		if ((match = rest.match(/^`([^`\n]+)`/))) {
			out.push({ kind: 'code', text: match[1] });
			i += match[0].length;
		} else if ((match = rest.match(/^\*\*((?:(?!\*\*).)+)\*\*/))) {
			out.push({ kind: 'bold', children: parseInline(match[1], resolveXref) });
			i += match[0].length;
		} else if ((match = rest.match(/^\*([^*\s](?:[^*\n]*?[^*\s])?)\*(?!\*)/))) {
			out.push({ kind: 'italic', children: parseInline(match[1], resolveXref) });
			i += match[0].length;
		} else if ((match = rest.match(/^\[([^\]]+)\]\(([^()\s]+)\)/))) {
			const url = match[2];
			if (isSafeUrl(url)) {
				out.push({
					kind: 'link',
					text: parseInline(match[1], resolveXref),
					url,
					external: /^https?:\/\//i.test(url)
				});
			} else {
				pushText(match[1]);
			}
			i += match[0].length;
		} else if ((match = rest.match(/^§(\d+(?:\.\d+)*)(?![\d.])/))) {
			out.push({
				kind: 'xref',
				label: match[0],
				target: match[1],
				slug: resolveXref(match[1])
			});
			i += match[0].length;
		} else if ((match = rest.match(BARE_URL_RE))) {
			const cleanUrl = match[0].replace(/[.,;:!?]+$/, '');
			if (isSafeUrl(cleanUrl)) {
				out.push({
					kind: 'link',
					text: [{ kind: 'text', text: cleanUrl }],
					url: cleanUrl,
					external: true
				});
				i += cleanUrl.length;
			} else {
				pushText(rest[0]);
				i += 1;
			}
		} else {
			pushText(rest[0]);
			i += 1;
		}
	}

	return out;
}

function makeSlugAllocator(): (rawHeading: string) => string {
	const counts = new Map<string, number>();
	return (rawHeading: string): string => {
		const base = slugifyHeading(rawHeading) || 'section';
		const seen = (counts.get(base) ?? 0) + 1;
		counts.set(base, seen);
		return seen === 1 ? base : `${base}-${seen}`;
	};
}

function collectSections(lines: string[]): Map<string, string> {
	const map = new Map<string, string>();
	const nextSlug = makeSlugAllocator();
	let inFence = false;
	let fenceChar = '';

	for (const line of lines) {
		if (inFence) {
			if (line.trim().startsWith(fenceChar)) inFence = false;
			continue;
		}
		const fence = line.match(FENCE_RE);
		if (fence) {
			inFence = true;
			fenceChar = fence[2].charAt(0).repeat(3);
			continue;
		}
		const heading = line.match(HEADING_RE);
		if (!heading) continue;
		const level = heading[1].length;
		if (level === 1) continue;
		const slug = nextSlug(heading[2]);
		const key = heading[2].match(SECTION_RE)?.[1];
		if (key && !map.has(key)) {
			map.set(key, slug);
		}
	}

	return map;
}

function splitTableRow(line: string): string[] {
	let trimmed = line.trim();
	if (trimmed.startsWith('|')) trimmed = trimmed.slice(1);
	if (trimmed.endsWith('|')) trimmed = trimmed.slice(0, -1);
	return trimmed.split('|').map((cell) => cell.trim());
}

function parseTable(
	lines: string[],
	start: number,
	resolveXref: XrefResolver
): { block: BlockNode; end: number } {
	const rawHeader = splitTableRow(lines[start]);
	const align: CellAlign[] = splitTableRow(lines[start + 1]).map((cell) => {
		const left = cell.startsWith(':');
		const right = cell.endsWith(':');
		return left && right ? 'center' : right ? 'right' : left ? 'left' : null;
	});

	let idx = start + 2;
	const rawRows: string[][] = [];
	while (idx < lines.length && lines[idx].includes('|') && !isBlank(lines[idx])) {
		rawRows.push(splitTableRow(lines[idx]));
		idx++;
	}

	const mapCells = (cells: string[]): InlineToken[][] =>
		cells.map((cell) => parseInline(cell, resolveXref));

	return {
		block: {
			kind: 'table',
			header: mapCells(rawHeader),
			align,
			rows: rawRows.map(mapCells)
		},
		end: idx
	};
}

interface RawListItem {
	kind: 'bullet' | 'ordered' | 'task';
	checked?: boolean;
	raw: string;
	children: RawListItem[];
}

function parseRawList(
	lines: string[],
	start: number,
	baseIndent: number
): { items: RawListItem[]; end: number } {
	const items: RawListItem[] = [];
	let i = start;

	while (i < lines.length) {
		const line = lines[i];
		if (isBlank(line)) break;
		const indent = indentOf(line);
		if (indent < baseIndent) break;

		const match = line.trim().match(ITEM_RE);
		if (!match) break;

		if (indent > baseIndent) {
			if (items.length === 0) break;
			const nested = parseRawList(lines, i, indent);
			items[items.length - 1].children.push(...nested.items);
			i = nested.end;
			continue;
		}

		let content = match[2];
		let kind: RawListItem['kind'] = /^\d+\.$/.test(match[1]) ? 'ordered' : 'bullet';
		let checked: boolean | undefined;

		const task = content.match(TASK_RE);
		if (task) {
			kind = 'task';
			checked = task[1].toLowerCase() === 'x';
			content = task[2];
		}

		const item: RawListItem = { kind, checked, raw: content, children: [] };
		items.push(item);
		i++;

		while (i < lines.length && !isBlank(lines[i]) && indentOf(lines[i]) > baseIndent) {
			const nextLine = lines[i];
			if (ITEM_RE.test(nextLine.trim())) {
				const nested = parseRawList(lines, i, indentOf(nextLine));
				item.children.push(...nested.items);
				i = nested.end;
			} else {
				item.raw += ` ${nextLine.trim()}`;
				i++;
			}
		}
	}

	return { items, end: i };
}

function finalizeListItems(items: RawListItem[], resolveXref: XrefResolver): ListItem[] {
	return items.map((item) => ({
		kind: item.kind,
		...(item.checked !== undefined ? { checked: item.checked } : {}),
		text: parseInline(item.raw, resolveXref),
		children: finalizeListItems(item.children, resolveXref)
	}));
}

function parseBlockSlice(
	lines: string[],
	resolveXref: XrefResolver,
	nextSlug: (raw: string) => string,
	extractFrontMatter: boolean
): {
	title: string | null;
	subtitle: string | null;
	meta: MetaField[];
	toc: TocEntry[];
	blocks: BlockNode[];
} {
	const blocks: BlockNode[] = [];
	const meta: MetaField[] = [];
	const toc: TocEntry[] = [];
	let title: string | null = null;
	let subtitle: string | null = null;
	let inHeaderRegion = extractFrontMatter;

	let i = 0;
	while (i < lines.length) {
		const line = lines[i];
		if (isBlank(line)) {
			i++;
			continue;
		}

		const fence = line.match(FENCE_RE);
		if (fence) {
			inHeaderRegion = false;
			const closeMarker = fence[2].charAt(0).repeat(3);
			let j = i + 1;
			const codeLines: string[] = [];
			while (j < lines.length && !lines[j].trim().startsWith(closeMarker)) {
				codeLines.push(lines[j]);
				j++;
			}
			blocks.push({
				kind: 'code',
				lang: fence[3] || null,
				code: codeLines.join('\n')
			});
			i = j + 1;
			continue;
		}

		const heading = line.match(HEADING_RE);
		if (heading) {
			const level = heading[1].length as 1 | 2 | 3 | 4;
			const rawText = heading[2];
			if (level === 1 && title === null && extractFrontMatter) {
				title = stripInlineSyntax(rawText);
				inHeaderRegion = true;
				i++;
				continue;
			}
			inHeaderRegion = false;
			const normalizedLevel = (level === 1 ? 2 : level) as 2 | 3 | 4;
			const slug = nextSlug(rawText);
			const sectionKey = rawText.match(SECTION_RE)?.[1] ?? null;
			const plainText = stripInlineSyntax(rawText);
			blocks.push({
				kind: 'heading',
				level: normalizedLevel,
				sectionKey,
				slug,
				plainText,
				text: parseInline(rawText, resolveXref)
			});
			if (normalizedLevel === 2 || normalizedLevel === 3) {
				toc.push({
					level: normalizedLevel,
					slug,
					sectionKey,
					label: plainText
				});
			}
			i++;
			continue;
		}

		if (inHeaderRegion) {
			const metaMatch = line.match(META_RE);
			if (metaMatch) {
				const rawVal = metaMatch[2].trim();
				meta.push({
					key: metaMatch[1].trim(),
					value: parseInline(rawVal, resolveXref),
					plainValue: stripInlineSyntax(rawVal)
				});
				i++;
				continue;
			}
			const subMatch = line.match(SUBTITLE_RE);
			if (subMatch && subtitle === null) {
				subtitle = subMatch[1].trim();
				i++;
				continue;
			}
			inHeaderRegion = false;
		}

		if (HR_RE.test(line.trim())) {
			blocks.push({ kind: 'hr' });
			i++;
			continue;
		}

		if (line.includes('|') && i + 1 < lines.length && SEP_RE.test(lines[i + 1])) {
			const parsed = parseTable(lines, i, resolveXref);
			blocks.push(parsed.block);
			i = parsed.end;
			continue;
		}

		if (ITEM_RE.test(line.trim())) {
			const { items, end } = parseRawList(lines, i, indentOf(line));
			const finalized = finalizeListItems(items, resolveXref);
			blocks.push({
				kind: 'list',
				ordered: finalized.length > 0 && finalized[0].kind === 'ordered',
				items: finalized
			});
			i = end;
			continue;
		}

		if (line.trimStart().startsWith('>')) {
			let j = i;
			const quoteLines: string[] = [];
			while (j < lines.length && lines[j].trimStart().startsWith('>')) {
				quoteLines.push(lines[j].trimStart().replace(/^>\s?/, ''));
				j++;
			}
			const nested = parseBlockSlice(quoteLines, resolveXref, nextSlug, false);
			blocks.push({ kind: 'quote', blocks: nested.blocks });
			i = j;
			continue;
		}

		let j = i;
		const paragraphLines: string[] = [line.trim()];
		while (j + 1 < lines.length) {
			const nextLine = lines[j + 1];
			if (
				isBlank(nextLine) ||
				HEADING_RE.test(nextLine) ||
				FENCE_RE.test(nextLine) ||
				HR_RE.test(nextLine.trim()) ||
				nextLine.trimStart().startsWith('>') ||
				ITEM_RE.test(nextLine.trim()) ||
				(nextLine.includes('|') && j + 2 < lines.length && SEP_RE.test(lines[j + 2]))
			) {
				break;
			}
			paragraphLines.push(nextLine.trim());
			j++;
		}
		blocks.push({ kind: 'paragraph', text: parseInline(paragraphLines.join(' '), resolveXref) });
		i = j + 1;
	}

	return { title, subtitle, meta, toc, blocks };
}

export function parseWhitepaperMarkdown(markdown: string): WhitepaperDoc {
	const normalized = markdown.replace(/\r\n?/g, '\n');
	const lines = normalized.split('\n');
	const sections = collectSections(lines);
	const resolveXref: XrefResolver = (key) => sections.get(key) ?? null;
	const nextSlug = makeSlugAllocator();
	const parsed = parseBlockSlice(lines, resolveXref, nextSlug, true);

	const words = normalized
		.replace(/```[\s\S]*?```/g, ' ')
		.replace(/[#*`|[\]()]/g, ' ')
		.trim()
		.split(/\s+/)
		.filter(Boolean).length;

	return {
		title: parsed.title ?? 'TheSafe.st: SafeSuperToken Whitepaper',
		subtitle: parsed.subtitle,
		meta: parsed.meta,
		toc: parsed.toc,
		blocks: parsed.blocks,
		sections,
		wordCount: words,
		readingMinutes: Math.max(1, Math.round(words / 230))
	};
}
