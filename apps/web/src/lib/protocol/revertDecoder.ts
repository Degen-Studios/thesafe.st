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
		'Opening phase guard: only one buy per wallet per block is allowed during the first 15 minutes after launch.',
	OpeningTxCapExceeded:
		'Opening phase tx cap: single buys are limited to 0.25% of supply during the first 15 minutes after launch. Try a smaller ETH amount.',
	OpeningBlockCapExceeded:
		'Opening phase block cap reached for this block. Wait for the next block and try again.',
	WalletCapExceeded:
		'Wallet holding cap exceeded: wallets are capped at 0.50% during the 15-minute opening phase and 1.00% permanently (W1 Whale Wall).',
	InsufficientSellable:
		'Amount exceeds your currently unlocked sellable balance. Tokens unlock linearly after the hard lockup period.',
	DirectTransferToProtocolAddress:
		'Direct transfers to protocol contract addresses are blocked by token safety rules.',

	// Bonding curve, DEX swap, and price impact guards
	PriceImpactTooHigh:
		'Single-trade spot price impact exceeds the permanent 3.00% protocol cap. Split your order into smaller trades.',
	BelowDustFloor:
		'Order size is below the permanent 0.0001 ETH dust floor enforced on-chain.',
	SlippageExceeded:
		'Output fell below your minimum slippage guard due to concurrent price movement. Refresh quote or widen slippage.',
	AlreadyGraduated:
		'This token has already graduated from the bonding curve to its sealed DEX pool.',
	CurveGraduated:
		'Bonding curve trading is complete; trade this token on its graduated DEX venue instead.',
	NotGraduated:
		'This action is only available after the token graduates from the bonding curve.',
	NotSealed: 'Liquidity position has not been sealed yet.',
	AlreadySealed: 'Liquidity position is already permanently sealed.',
	InsufficientCurveEth: 'Bonding curve reserve has insufficient ETH for this sell size.',
	InvalidCurveInput: 'Enter a valid non-zero trade amount and slippage guard.',

	// FDC, T1 Treasury, and T2 Circuit Breaker
	CooldownActive:
		'Treasury cooldown active: autonomous T3 actions require at least 1 hour between executions.',
	CircuitBreakerActive:
		'T2 Circuit Breaker is currently active (1h outflow pause due to anomalous sell volume). Spot trading remains open.',
	BelowActionFloor:
		'Contract ETH balance is below the 0.05 ETH minimum action floor required to trigger this crank.',
	TwapDeviationTooHigh:
		'Spot price deviates more than 5% from the TWAP reference band; T3 treasury actions pause until price stabilizes.',
	NoObservations: 'TWAP oracle needs additional swap observations before this treasury action can run.',
	NothingToClaim: 'There is currently no claimable balance available for your wallet.',

	// Birthday Boost & Creator quarterly updates
	CommitWindowClosed:
		'Birthday Boost commit window closed (commits are accepted during hours 0 to 42 of the 48h window).',
	OutsideClaimWindow:
		'Birthday Boost claim window is not currently open for this epoch (opens 365 days after cohort close for 48 hours).',
	RevealDelayNotMet:
		'Wait at least 2 blocks after your commit transaction before submitting the reveal.',
	NoEligibleCohort: 'Your wallet holds no eligible token balance in this Birthday Boost epoch.',
	NoValidCommit: 'No active commit hash was found for your wallet in this epoch.',
	InvalidReveal: 'Reveal salt does not match the committed hash. Check the exact 32-byte hex salt.',
	AlreadyCommittedOrForfeited: 'This cohort has already been committed, claimed, or forfeited.',
	EpochNotSweepable: 'This epoch has not expired yet and cannot be swept to T1 treasury.',
	OneClaimPerBlock: 'Only one Birthday Boost claim per block is allowed. Try again in the next block.',
	UpdateSpacingNotMet:
		'Creator updates must be spaced at least 7 days apart (3 updates per 91-day quarter).',
	QuarterNotForfeitable: 'Current creator quarter has not ended yet.',

	// CTO Governance & Payout Timelock
	OnlyOwner: 'Only the current CTO owner address can perform this action.',
	InvalidAddress: 'Provided EVM address is invalid, zero, or unchanged.',
	TimelockNotReady: '48-hour payout address timelock has not elapsed yet.',
	MinHoldingAgeNotMet:
		'CTO governance requires at least 14 days of continuous token holding age prior to snapshot.',
	BelowProposalThreshold:
		'Proposing a CTO successor requires at least 0.50% of circulating supply in 14-day TWAB.',
	ProposalNotFound: 'No CTO proposal exists with that proposal ID.',
	VotingClosed: 'Voting for this CTO proposal has closed (7-day vote window ended).',
	VotingStillActive: 'Cannot execute yet: the 7-day CTO voting period is still active.',
	AlreadyVoted: 'This wallet has already voted on this CTO proposal.',
	ZeroVotingWeight: 'Your wallet has zero 14-day TWAB voting weight at this proposal snapshot.',
	AlreadyExecuted: 'This CTO proposal has already been executed.',
	QuorumNotMet: 'Proposal failed to reach the 10% circulating-supply quorum.',
	ProposalDefeated: 'Proposal did not achieve >50% approval (For votes must exceed Against votes).',
	ProposalExpired: 'Execution window expired (proposals must be executed within 7 days after voting ends).',
	ProposalSuperseded: 'This proposal was superseded by a more recent executed CTO takeover.',

	// Factory launch validation & ERC20 standard errors
	InvalidLockupPeriod: 'Hard lockup period must be between 3 days and 14 days.',
	InvalidCreatorFee: 'Creator buy and sell fees must each be between 0.00% and 2.00% (0 to 200 bps).',
	InvalidMetadata: 'Token name (1 to 64 chars) and symbol (1 to 32 chars) must be non-empty.',
	VenueNotSupportedOnChain: 'Selected DEX venue is not enabled on this network. Switch to Uniswap V4.',
	ChainNotAdmitted: 'This network is not admitted in the protocol configuration.',
	ERC20InsufficientAllowance: 'Token allowance is too low. Approve the contract before selling.',
	ERC20InsufficientBalance: 'Token balance is insufficient for this amount.',
	EthTransferFailed: 'ETH transfer failed. Smart wallets can claim queued ETH via pending payouts.',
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
