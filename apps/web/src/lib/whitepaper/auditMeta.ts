// apps/web/src/lib/whitepaper/auditMeta.ts
// Static metadata for the public-clean Open Security Review bundle (v1.0.0-rc1).
// Verified against apps/web/static/downloads/thesafest-audit-v1.0.0-rc1.tar.gz in unit tests.

export interface AuditBundleMeta {
	readonly filename: string;
	readonly downloadPath: string;
	readonly sha256: string;
	readonly bytes: number;
	readonly freezeTag: string;
	readonly freezeCommit: string;
	readonly shortCommit: string;
	readonly repoUrl: string;
	readonly disclosureUrl: string;
	readonly scopeStats: {
		readonly contracts: number;
		readonly libraries: number;
		readonly tests: number;
		readonly invariants: number;
		readonly preAuditFixes: number;
	};
}

export const AUDIT_BUNDLE_META: AuditBundleMeta = {
	filename: 'thesafest-audit-v1.0.0-rc1.tar.gz',
	downloadPath: '/downloads/thesafest-audit-v1.0.0-rc1.tar.gz',
	sha256: 'faacf773f0088dd0bf7645149c07ca2064b4bb584302cd20dd87b49c058b89e0',
	bytes: 198473,
	freezeTag: 'v1.0.0-rc1',
	freezeCommit: '7b2cb80baeee8fc160b934ec5939d6c387282e8d',
	shortCommit: '7b2cb80',
	repoUrl: 'https://gitlab.com/degen-studios/thesafe.st/safe.st',
	disclosureUrl: 'https://gitlab.com/degen-studios/thesafe.st/safe.st/-/issues/new',
	scopeStats: {
		contracts: 16,
		libraries: 7,
		tests: 49,
		invariants: 8,
		preAuditFixes: 5
	}
};

export function formatBundleKilobytes(bytes: number): string {
	return `${Math.round(bytes / 1024)} KB`;
}
