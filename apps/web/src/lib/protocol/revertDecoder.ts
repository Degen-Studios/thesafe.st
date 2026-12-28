// apps/web/src/lib/protocol/revertDecoder.ts
import { decodeErrorResult, type Abi, type Hex } from 'viem';

import { ABIS } from './abis.ts';

const ALL_PROTOCOL_ERROR_ABIS: Abi = (() => {
	const seen = new Set<string>();
	const items: Abi[number][] = [];
	for (const abi of Object.values(ABIS)) {
		for (const item of abi) {
			if (item.type !== 'error') continue;
			const sig = `${item.name}(${(item.inputs ?? []).map((i) => i.type).join(',')})`;
			if (seen.has(sig)) continue;
			seen.add(sig);
			items.push(item);
		}
	}
	return items;
})();

const ERROR_EXPLANATIONS: Record<string, string> = {
	// Opening phase, whale wall, and lockup guards
	OneBuyPerBlockInOpeningPhase:
		'Launch protection: only one buy per wallet per block is allowed during the opening phase.',
	OpeningTxCapExceeded:
		'Opening phase tx cap: single buys are limited to 0.25% of supply during the opening phase. Try a smaller ETH amount.',
	OpeningBlockCapExceeded:
		'Too many buys happened in this block during the opening phase. Wait a few seconds and try again.',
	WalletCapExceeded:
		'Wallet cap reached: one wallet can hold at most 0.50% during the opening phase and 1.00% permanently (Whale Wall).',
	InsufficientSellable:
		'Amount is more than your currently unlocked balance. Your tokens unlock steadily after the lockup period.',
	DirectTransferToProtocolAddress:
		'You cannot send tokens directly to protocol contract addresses.',

	// Bonding curve, DEX swap, and price impact guards
	PriceImpactTooHigh:
		'This trade would move the price more than the permanent 3.00% cap. Split it into smaller trades.',
	BelowDustFloor:
		'Minimum trade size is 0.0001 ETH. Enter a slightly larger amount.',
	SlippageExceeded:
		'Price moved past your max slippage setting while the trade was sent. Refresh the quote or raise slippage.',
	AlreadyGraduated:
		'This token has already graduated from the launch curve to its permanently locked Uniswap pool.',
	CurveGraduated:
		'Launch curve trading is finished. Trade this token on Uniswap instead.',
	NotGraduated:
		'This action unlocks after the token graduates from the launch curve.',
	NotSealed: 'Liquidity has not been locked yet.',
	AlreadySealed: 'Liquidity is already permanently locked.',
	InsufficientCurveEth: 'The launch curve does not hold enough ETH for a sell this large. Try a smaller amount.',
	InvalidCurveInput: 'Enter a valid trade amount above zero.',

	// FDC, T1 Treasury, and T2 Circuit Breaker
	CooldownActive:
		'Treasury actions wait at least 1 hour between runs. Try again later.',
	CircuitBreakerActive:
		'Treasury safety pause is active for 1 hour after heavy selling. Buying and selling still work normally.',
	BelowActionFloor:
		'At least 0.05 ETH needs to build up before this maintenance action can run.',
	TwapDeviationTooHigh:
		'Price moved more than 5% from its recent average. Treasury actions wait until price settles.',
	NoObservations: 'A few more trades are needed to establish an average price before this treasury action can run.',
	NothingToClaim: 'You have nothing ready to claim right now.',

	// Birthday Boost & Creator quarterly updates
	CommitWindowClosed:
		'Birthday Boost Step 1 closed (open during hours 0 to 42 of the 48h window).',
	OutsideClaimWindow:
		'Birthday Boost claim window is not open yet for this period (opens 365 days after the period ends, for 48 hours).',
	RevealDelayNotMet:
		'Wait at least 2 blocks (a few seconds) after Step 1 before claiming your bonus.',
	NoEligibleCohort: 'Your wallet has no eligible tokens in this 1-year bonus period.',
	NoValidCommit: 'No Step 1 claim lock-in was found for your wallet in this period.',
	InvalidReveal: 'That secret code does not match what you locked in during Step 1. Check the exact 0x code.',
	AlreadyCommittedOrForfeited: 'This bonus period has already been locked in, claimed, or expired.',
	EpochNotSweepable: 'This bonus period has not expired yet.',
	OneClaimPerBlock: 'Only one holder bonus claim per block is allowed. Try again in a few seconds.',
	UpdateSpacingNotMet:
		'Creator updates must be spaced at least 7 days apart (3 updates per 91-day quarter).',
	QuarterNotForfeitable: 'Current creator quarter has not ended yet.',

	// CTO Governance & Payout Timelock
	OnlyOwner: 'Only the current takeover owner address can run this action.',
	InvalidAddress: 'Enter a valid 0x wallet address that is different from the current one.',
	TimelockNotReady: '48-hour payout address wait period has not finished yet.',
	MinHoldingAgeNotMet:
		'Community takeover voting requires holding this token for at least 14 days straight.',
	BelowProposalThreshold:
		'Starting a community takeover vote requires at least 0.50% of supply (14-day average balance).',
	ProposalNotFound: 'No community takeover vote exists with that ID.',
	VotingClosed: 'Voting for this takeover proposal has ended (7-day window closed).',
	VotingStillActive: 'Cannot run yet: the 7-day voting period is still open.',
	AlreadyVoted: 'This wallet has already voted on this takeover proposal.',
	ZeroVotingWeight: 'Your wallet had no 14-day average balance when this takeover vote started.',
	AlreadyExecuted: 'This takeover proposal has already been executed.',
	QuorumNotMet: 'Proposal did not reach the 10% supply turnout needed to pass.',
	ProposalDefeated: 'Proposal did not pass (For votes must beat Against votes).',
	ProposalExpired: 'Execution window expired (proposals must be executed within 7 days after voting ends).',
	ProposalSuperseded: 'This proposal was superseded by a newer completed takeover.',

	// Factory launch validation & ERC20 standard errors
	InvalidLockupPeriod: 'Lockup period must be between 3 days and 14 days.',
	InvalidCreatorFee: 'Creator buy and sell fees must each be between 0.00% and 2.00%.',
	InvalidMetadata: 'Token name (1 to 64 chars) and symbol (1 to 32 chars) cannot be empty.',
	VenueNotSupportedOnChain: 'That exchange is not available on this network. Switch to Uniswap V4.',
	ChainNotAdmitted: 'This network is not enabled yet.',
	ERC20InsufficientAllowance: 'Approve token spending in your wallet before selling.',
	ERC20InsufficientBalance: 'You do not have enough tokens in your wallet for that amount.',
	EthTransferFailed: 'ETH transfer failed. Smart wallets can withdraw queued ETH from the pending payout banner.',
	ZeroAmount: 'Amount must be greater than zero.',

	// v1 to v1.1 burn-to-claim migration guards
	ExceedsEligibleBalance:
		'The burn amount is more than your eligible v1 balance. Check your v1 token holdings, then try again with the eligible amount.',
	InsufficientVaultBalance:
		'The migration vault does not have enough tokens to cover this claim yet. Try again a little later.',
	BurnTransferFailed:
		'Moving your v1 tokens for the burn failed. Check your token allowance and balance, then try again.',
	ExactBurnMismatch:
		'This migration requires an exact burn amount. Resubmit with the exact eligible amount, no more and no less.',
	ClaimTransferFailed: 'Sending your claimed v1.1 tokens failed. Try again in a moment.',
	AlreadyMigrated: 'This wallet has already migrated its v1 tokens to v1.1. There is nothing left to claim.',
	InvalidV1Token: 'This token is not a valid v1 launch token for migration. Check the token address.',
	InvalidMigrationReserve:
		'The migration reserve settings are invalid, so migration is paused until the reserve is fixed.',
	InvalidCutoff: 'The migration cutoff time is invalid or out of range. Try again later.',
	ZeroAddress:
		'One of the addresses in this migration transaction is the zero address. Check the contract address and try again.'
};

function isHexRevertData(val: unknown): val is Hex {
	return typeof val === 'string' && /^0x[0-9a-fA-F]{8,}$/.test(val);
}

/**
 * Recursively locates raw 0x-prefixed revert hex data inside Viem or JSON-RPC errors.
 */
export function extractRevertHex(err: unknown, depth = 0): Hex | null {
	if (!err || depth > 6) return null;
	if (isHexRevertData(err)) return err;

	if (typeof err === 'object') {
		const rec = err as Record<string, unknown>;
		for (const key of ['raw', 'data']) {
			const candidate = rec[key];
			if (isHexRevertData(candidate)) return candidate;
			if (candidate && typeof candidate === 'object') {
				const nested = extractRevertHex(candidate, depth + 1);
				if (nested) return nested;
			}
		}
		for (const key of ['cause', 'error', 'details']) {
			if (rec[key]) {
				const nested = extractRevertHex(rec[key], depth + 1);
				if (nested) return nested;
			}
		}
	}

	if (typeof err === 'string') {
		const match = /0x[0-9a-fA-F]{8,}/.exec(err);
		if (match) return match[0] as Hex;
	}
	return null;
}

function collectErrorText(err: unknown, depth = 0): string {
	if (!err || depth > 5) return '';
	if (typeof err === 'string') return err;
	if (typeof err !== 'object') return '';
	const rec = err as Record<string, unknown>;
	const parts: string[] = [];
	for (const key of ['name', 'shortMessage', 'details', 'message', 'reason']) {
		if (typeof rec[key] === 'string') parts.push(rec[key] as string);
	}
	if (Array.isArray(rec.metaMessages)) {
		for (const m of rec.metaMessages) {
			if (typeof m === 'string') parts.push(m);
		}
	}
	if (rec.cause) parts.push(collectErrorText(rec.cause, depth + 1));
	return parts.join('\n');
}

function findDecodedErrorName(err: unknown, depth = 0): string | null {
	if (!err || depth > 6 || typeof err !== 'object') return null;
	const rec = err as Record<string, unknown>;
	if (typeof rec.errorName === 'string' && rec.errorName.length > 0) {
		return rec.errorName;
	}
	if (rec.data && typeof rec.data === 'object') {
		const nested = findDecodedErrorName(rec.data, depth + 1);
		if (nested) return nested;
	}
	if (rec.cause) {
		return findDecodedErrorName(rec.cause, depth + 1);
	}
	return null;
}

function findNumericCode(err: unknown, depth = 0): number | null {
	if (!err || depth > 6 || typeof err !== 'object') return null;
	const rec = err as Record<string, unknown>;
	if (typeof rec.code === 'number') return rec.code;
	if (rec.cause) return findNumericCode(rec.cause, depth + 1);
	return null;
}

const BOILERPLATE_LINE_RE =
	/^(contract call|request arguments|raw call arguments|version|account|address|chain id|docs|sender|gas|nonce|data|to|from|value)\b/i;

function truncateReason(line: string, maxLen = 200): string {
	const cleaned = line.replace(/\s+/g, ' ').trim();
	return cleaned.length > maxLen ? `${cleaned.slice(0, maxLen - 3)}...` : cleaned;
}

function extractReadableLine(text: string): string | null {
	const lines = text
		.split('\n')
		.map((l) => l.trim())
		.filter((l) => l.length > 0 && !BOILERPLATE_LINE_RE.test(l));
	if (lines.length === 0) return null;

	const first = lines[0];
	if (first.endsWith(':')) {
		const detail = lines.slice(1).find((l) => !l.endsWith(':'));
		if (detail) {
			return truncateReason(`${first} ${detail}`);
		}
		return null;
	}
	return truncateReason(first);
}

/**
 * Decodes Viem / wallet / Solidity custom revert errors into concise, human-readable guidance.
 */
export function decodeProtocolError(
	err: unknown,
	fallback = 'Transaction reverted or was rejected.'
): string {
	const fullText = collectErrorText(err);
	const lower = fullText.toLowerCase();
	const code = findNumericCode(err);

	if (
		code === 4001 ||
		lower.includes('user rejected') ||
		lower.includes('user denied') ||
		lower.includes('rejected the request') ||
		lower.includes('action_rejected')
	) {
		return 'Transaction cancelled in wallet.';
	}

	if (code === 4100 || lower.includes('not been authorized')) {
		return 'Wallet session needs re-authorization on this network. Disconnect and reconnect your wallet, then try again.';
	}

	if (
		lower.includes('insufficient funds for gas') ||
		lower.includes('insufficient funds for transfer') ||
		lower.includes('exceeds the balance of the account')
	) {
		return 'Insufficient ETH in your wallet to cover the transaction value and gas.';
	}

	// 1. Check already-decoded Viem ContractFunctionRevertedError errorName.
	const existingName = findDecodedErrorName(err);
	if (existingName && ERROR_EXPLANATIONS[existingName]) {
		return ERROR_EXPLANATIONS[existingName];
	}

	// 2. Try decoding raw revert hex data against all 11 canonical protocol ABIs.
	const rawHex = extractRevertHex(err);
	if (rawHex) {
		try {
			const decoded = decodeErrorResult({
				abi: ALL_PROTOCOL_ERROR_ABIS,
				data: rawHex
			});
			if (decoded.errorName && ERROR_EXPLANATIONS[decoded.errorName]) {
				return ERROR_EXPLANATIONS[decoded.errorName];
			}
			if (decoded.errorName) {
				return `Contract reverted with ${decoded.errorName}.`;
			}
		} catch {
			// Fall through to text matching.
		}
	}

	// 3. Match custom error names embedded in RPC error messages.
	for (const [name, explanation] of Object.entries(ERROR_EXPLANATIONS)) {
		if (fullText.includes(name)) {
			return explanation;
		}
	}

	// 4. Clean short fallback without raw calldata blobs or dangling colons.
	if (err && typeof err === 'object') {
		const rec = err as Record<string, unknown>;
		for (const key of ['shortMessage', 'details', 'message']) {
			const val = rec[key];
			if (typeof val === 'string' && val.trim()) {
				const readable = extractReadableLine(val);
				if (readable) return readable;
			}
		}
		const fromFull = extractReadableLine(fullText);
		if (fromFull) return fromFull;
		if (typeof rec.shortMessage === 'string' && rec.shortMessage.trim()) {
			return truncateReason(rec.shortMessage.split('\n')[0]);
		}
	}
	if (typeof err === 'string' && err.trim()) {
		return truncateReason(err);
	}
	return fallback;
}
