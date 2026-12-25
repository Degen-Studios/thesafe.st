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

import { getChainById } from './protocol/chains';

declare global {
	interface Window {
		ethereum?: EIP1193Provider & {
			on?: (event: string, listener: (...args: unknown[]) => void) => void;
			removeListener?: (event: string, listener: (...args: unknown[]) => void) => void;
		};
	}
}

class WalletStore {
	address = $state<Address | null>(null);
	chainId = $state<number | null>(null);
	selectedChainId = $state<number>(84532);
	connecting = $state<boolean>(false);
	error = $state<string | null>(null);
	private listenersBound = false;

	get isConnected(): boolean {
		return this.address !== null;
	}

	get hasProvider(): boolean {
		return browser && Boolean(window.ethereum);
	}

	get wrongNetwork(): boolean {
		return this.chainId !== null && this.chainId !== this.selectedChainId;
	}

	private bindListeners() {
		if (!browser || !window.ethereum?.on || this.listenersBound) return;
		this.listenersBound = true;

		window.ethereum.on('accountsChanged', (accounts: unknown) => {
			const list = Array.isArray(accounts) ? (accounts as Address[]) : [];
			this.address = list[0] ?? null;
		});

		window.ethereum.on('chainChanged', (hexChainId: unknown) => {
			if (typeof hexChainId === 'string') {
				this.chainId = Number.parseInt(hexChainId, 16);
			}
		});
	}

	async reconnectSilently() {
		if (!browser || !window.ethereum) return;
		this.bindListeners();
		try {
			const accounts = (await window.ethereum.request({
				method: 'eth_accounts'
			})) as Address[];
			if (accounts.length > 0) {
				this.address = accounts[0];
				const hexId = (await window.ethereum.request({
					method: 'eth_chainId'
				})) as string;
				this.chainId = Number.parseInt(hexId, 16);
			}
		} catch {
			// Silent reconnect ignores locked wallet errors.
		}
	}

	async connect() {
		if (!browser || !window.ethereum) {
			this.error = 'No browser wallet detected. Install MetaMask, Rabby, or Coinbase Wallet.';
			return;
		}
		this.connecting = true;
		this.error = null;
		this.bindListeners();

		try {
			const accounts = (await window.ethereum.request({
				method: 'eth_requestAccounts'
			})) as Address[];
			this.address = accounts[0] ?? null;
			const hexId = (await window.ethereum.request({
				method: 'eth_chainId'
			})) as string;
			this.chainId = Number.parseInt(hexId, 16);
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
	}

	async switchChain(targetChainId: number) {
		if (!browser || !window.ethereum) {
			this.error = 'No injected EIP-1193 wallet found.';
			return;
		}
		const target = getChainById(targetChainId);
		const hexId = `0x${targetChainId.toString(16)}`;
		this.error = null;

		try {
			await window.ethereum.request({
				method: 'wallet_switchEthereumChain',
				params: [{ chainId: hexId }]
			});
			this.chainId = targetChainId;
			this.selectedChainId = targetChainId;
		} catch (err: unknown) {
			const code = (err as { code?: number })?.code;
			if (code === 4902 && target) {
				try {
					await window.ethereum.request({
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

	getWalletClient(chainId = this.selectedChainId): WalletClient {
		if (!browser || !window.ethereum) {
			throw new Error('Connect a browser wallet first.');
		}
		if (!this.address) {
			throw new Error('Connect your wallet before submitting a transaction.');
		}
		const chain: Chain = getChainById(chainId);
		return createWalletClient({
			account: this.address,
			chain,
			transport: custom(window.ethereum)
		});
	}
}

export const wallet = new WalletStore();
