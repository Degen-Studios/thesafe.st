// apps/web/src/lib/wallet.svelte.ts
import { browser } from '$app/env';
import {
	createWalletClient,
	custom,
	type Address,
	type Chain,
	type EIP1193Provider,
	type WalletClient
} from 'viem';

import { DEFAULT_CHAIN_ID, getChainById } from './protocol/chains';
import { parseWalletChainId } from './protocol/walletChain';

const LAST_WALLET_RDNS_KEY = 'safest:lastWalletRdns';

export interface InjectedProvider
	extends Omit<EIP1193Provider, 'on' | 'removeListener'> {
	on?: (event: string, listener: (...args: unknown[]) => void) => void;
	removeListener?: (event: string, listener: (...args: unknown[]) => void) => void;
	isMetaMask?: boolean;
	isPhantom?: boolean;
}

export interface EIP6963ProviderInfo {
	uuid: string;
	name: string;
	icon: string;
	rdns: string;
}

export interface EIP6963ProviderDetail {
	info: EIP6963ProviderInfo;
	provider: InjectedProvider;
}

interface EIP6963AnnounceEvent extends Event {
	detail?: EIP6963ProviderDetail;
}

declare global {
	interface Window {
		ethereum?: InjectedProvider;
	}
}

class WalletStore {
	address = $state<Address | null>(null);
	chainId = $state<number | null>(null);
	selectedChainId = $state<number>(DEFAULT_CHAIN_ID);
	connecting = $state<boolean>(false);
	error = $state<string | null>(null);
	discoveredWallets = $state<EIP6963ProviderDetail[]>([]);
	activeWalletName = $state<string | null>(null);

	private activeProvider: InjectedProvider | null = null;
	private boundProvider: InjectedProvider | null = null;
	private discoveryStarted = false;

	constructor() {
		if (browser) {
			this.startDiscovery();
			window.addEventListener('focus', () => void this.refreshChainId());
			document.addEventListener('visibilitychange', this.handleVisibilityChange);
		}
	}

	get isConnected(): boolean {
		return this.address !== null;
	}

	get hasProvider(): boolean {
		return browser && (this.discoveredWallets.length > 0 || Boolean(window.ethereum));
	}

	get wrongNetwork(): boolean {
		return this.chainId !== null && this.chainId !== this.selectedChainId;
	}

	startDiscovery() {
		if (!browser || this.discoveryStarted) return;
		this.discoveryStarted = true;

		window.addEventListener('eip6963:announceProvider', (event: Event) => {
			const detail = (event as EIP6963AnnounceEvent).detail;
			if (!detail?.info) return;
			const isDuplicate = this.discoveredWallets.some(
				(existing) =>
					existing.info.uuid === detail.info.uuid || existing.info.rdns === detail.info.rdns
			);
			if (!isDuplicate) {
				this.discoveredWallets = [...this.discoveredWallets, detail];
			}
		});

		window.dispatchEvent(new Event('eip6963:requestProvider'));
	}

	private handleAccountsChanged = (accounts: unknown) => {
		const list = Array.isArray(accounts) ? (accounts as Address[]) : [];
		this.address = list[0] ?? null;
	};

	private handleChainChanged = (chainId: unknown) => {
		const parsed = parseWalletChainId(chainId);
		if (parsed !== null) {
			this.chainId = parsed;
		}
	};

	/** Re-reads eth_chainId from the active wallet, for example when the tab regains focus. */
	private refreshChainId = async () => {
		const provider = this.activeProvider;
		if (!browser || !provider || !this.address) return;
		try {
			const parsed = parseWalletChainId(await provider.request({ method: 'eth_chainId' }));
			if (parsed !== null) this.chainId = parsed;
		} catch {
			// Keep the last known chain if the wallet does not answer.
		}
	};

	private handleVisibilityChange = () => {
		if (document.visibilityState === 'visible') void this.refreshChainId();
	};

	private bindListeners(provider: InjectedProvider) {
		if (!browser || this.boundProvider === provider) return;

		this.boundProvider?.removeListener?.('accountsChanged', this.handleAccountsChanged);
		this.boundProvider?.removeListener?.('chainChanged', this.handleChainChanged);

		this.boundProvider = provider;
		provider.on?.('accountsChanged', this.handleAccountsChanged);
		provider.on?.('chainChanged', this.handleChainChanged);
	}

	private readLastRdns(): string | null {
		try {
			return window.localStorage.getItem(LAST_WALLET_RDNS_KEY);
		} catch {
			return null;
		}
	}

	private saveLastRdns(rdns: string) {
		try {
			window.localStorage.setItem(LAST_WALLET_RDNS_KEY, rdns);
		} catch {
			// localStorage can throw in private browsing modes.
		}
	}

	resolveDefaultProvider(): EIP6963ProviderDetail | null {
		if (this.activeProvider) {
			const match = this.discoveredWallets.find((w) => w.provider === this.activeProvider);
			if (match) return match;
			return {
				info: {
					uuid: 'active',
					name: this.activeWalletName ?? 'Browser Wallet',
					icon: '',
					rdns: this.readLastRdns() ?? 'browser'
				},
				provider: this.activeProvider
			};
		}

		const savedRdns = this.readLastRdns();
		if (savedRdns) {
			const saved = this.discoveredWallets.find((w) => w.info.rdns === savedRdns);
			if (saved) return saved;
		}

		const metamask = this.discoveredWallets.find(
			(w) => w.info.rdns.includes('metamask') || w.info.name.toLowerCase().includes('metamask')
		);
		if (metamask) return metamask;

		if (this.discoveredWallets.length > 0) {
			return this.discoveredWallets[0];
		}

		if (window.ethereum) {
			return {
				info: { uuid: 'injected', name: 'Browser Wallet', icon: '', rdns: 'browser-injected' },
				provider: window.ethereum
			};
		}

		return null;
	}

	async reconnectSilently() {
		if (!browser) return;
		this.startDiscovery();
		// Give announced wallets a brief moment to send their announcements.
		await new Promise((resolve) => setTimeout(resolve, 50));

		const savedRdns = this.readLastRdns();
		const candidates: { provider: InjectedProvider; name: string }[] = [];
		if (savedRdns) {
			const saved = this.discoveredWallets.find((w) => w.info.rdns === savedRdns);
			if (saved) candidates.push({ provider: saved.provider, name: saved.info.name });
		}
		for (const discovered of this.discoveredWallets) {
			if (savedRdns && discovered.info.rdns === savedRdns) continue;
			candidates.push({ provider: discovered.provider, name: discovered.info.name });
		}
		if (window.ethereum) {
			candidates.push({ provider: window.ethereum, name: 'Browser Wallet' });
		}

		for (const candidate of candidates) {
			try {
				const accounts = (await candidate.provider.request({
					method: 'eth_accounts'
				})) as Address[];
				if (accounts.length > 0) {
					this.activeProvider = candidate.provider;
					this.activeWalletName = candidate.name;
					this.bindListeners(candidate.provider);
					this.address = accounts[0];
					const hexId = (await candidate.provider.request({
						method: 'eth_chainId'
					})) as string;
					this.chainId = parseWalletChainId(hexId);
					return;
				}
			} catch {
				// Silent reconnect ignores locked wallet errors.
			}
		}
	}

	async connect(detail?: EIP6963ProviderDetail) {
		if (!browser) {
			this.error = 'Wallet connections are only available in a browser.';
			return;
		}
		const target = detail ?? this.resolveDefaultProvider();
		if (!target) {
			this.error = 'No browser wallet detected. Install MetaMask, Rabby, or Coinbase Wallet.';
			return;
		}

		this.connecting = true;
		this.error = null;
		if (detail) {
			this.saveLastRdns(detail.info.rdns);
		}
		this.activeProvider = target.provider;
		this.activeWalletName = target.info.name;
		this.bindListeners(target.provider);

		try {
			const accounts = (await target.provider.request({
				method: 'eth_requestAccounts'
			})) as Address[];
			this.address = accounts[0] ?? null;
			const hexId = (await target.provider.request({
				method: 'eth_chainId'
			})) as string;
			this.chainId = parseWalletChainId(hexId);
		} catch (err) {
			this.error = err instanceof Error ? err.message : 'Wallet connection rejected.';
		} finally {
			this.connecting = false;
		}
	}

	disconnect() {
		this.address = null;
		this.chainId = null;
		this.error = null;
		this.activeWalletName = null;
		this.activeProvider = null;
		try {
			window.localStorage.removeItem(LAST_WALLET_RDNS_KEY);
		} catch {
			// localStorage can throw in private browsing modes.
		}
	}

	async switchChain(targetChainId: number) {
		const provider = this.activeProvider ?? this.resolveDefaultProvider()?.provider;
		if (!browser || !provider) {
			this.error = 'No injected EIP-1193 wallet found.';
			return;
		}
		const target = getChainById(targetChainId);
		const hexId = `0x${targetChainId.toString(16)}`;
		this.error = null;

		try {
			await provider.request({
				method: 'wallet_switchEthereumChain',
				params: [{ chainId: hexId }]
			});
			this.chainId = targetChainId;
			this.selectedChainId = targetChainId;
		} catch (err: unknown) {
			const code = (err as { code?: number })?.code;
			if (code === 4902 && target) {
				try {
					await provider.request({
						method: 'wallet_addEthereumChain',
						params: [
							{
								chainId: hexId,
								chainName: target.name,
								nativeCurrency: target.nativeCurrency,
								rpcUrls: target.rpcUrls.default.http,
								blockExplorerUrls: target.blockExplorers?.default
									? [target.blockExplorers.default.url]
									: undefined
							}
						]
					});
					this.chainId = targetChainId;
					this.selectedChainId = targetChainId;
					return;
				} catch (addErr) {
					this.error =
						addErr instanceof Error ? addErr.message : 'Failed to add network to wallet.';
					return;
				}
			}
			this.error = err instanceof Error ? err.message : 'Failed to switch network.';
		}
	}

	private isUnauthorizedError(err: unknown, depth = 0): boolean {
		if (!err || depth > 4 || typeof err !== 'object') return false;
		const rec = err as { code?: unknown; message?: unknown; cause?: unknown };
		if (rec.code === 4100) return true;
		if (
			typeof rec.message === 'string' &&
			rec.message.toLowerCase().includes('not been authorized')
		) {
			return true;
		}
		return this.isUnauthorizedError(rec.cause, depth + 1);
	}

	/**
	 * Refreshes CAIP-25 wallet session permissions on the active chain.
	 * Workaround for MetaMask v13+ throwing 4100 on eth_sendTransaction
	 * immediately after wallet_addEthereumChain adds a new network.
	 */
	private async refreshAuthorization(provider: InjectedProvider) {
		try {
			await provider.request({
				method: 'wallet_revokePermissions',
				params: [{ eth_accounts: {} }] as never
			});
		} catch {
			// Some wallets do not support wallet_revokePermissions; continue to eth_requestAccounts.
		}
		const accounts = (await provider.request({
			method: 'eth_requestAccounts'
		})) as Address[];
		this.address = accounts[0] ?? this.address;
		this.error = null;
		const hexId = (await provider.request({
			method: 'eth_chainId'
		})) as string;
		this.chainId = parseWalletChainId(hexId);
	}

	private wrapProviderForWrite(provider: InjectedProvider): {
		request: (args: { method: string; params?: unknown }) => Promise<unknown>;
	} {
		const forward = (args: { method: string; params?: unknown }) =>
			provider.request(args as Parameters<InjectedProvider['request']>[0]);
		return {
			request: async (args) => {
				try {
					return await forward(args);
				} catch (err) {
					const isWriteMethod =
						args.method === 'eth_sendTransaction' ||
						args.method === 'eth_signTransaction' ||
						args.method === 'personal_sign';
					if (!isWriteMethod || !this.isUnauthorizedError(err)) {
						throw err;
					}
					await this.refreshAuthorization(provider);
					return forward(args);
				}
			}
		};
	}

	getWalletClient(chainId = this.selectedChainId): WalletClient {
		const provider = this.activeProvider ?? this.resolveDefaultProvider()?.provider;
		if (!browser || !provider) {
			throw new Error('Connect a browser wallet first.');
		}
		if (!this.address) {
			throw new Error('Connect your wallet before submitting a transaction.');
		}
		const chain: Chain = getChainById(chainId);
		return createWalletClient({
			account: this.address,
			chain,
			transport: custom(this.wrapProviderForWrite(provider))
		});
	}
}

export const wallet = new WalletStore();