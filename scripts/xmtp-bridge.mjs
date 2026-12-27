// scripts/xmtp-bridge.mjs
// Lightweight Node 22+ companion XMTP sender bridge for safest-api unlock alerts.
// Keeps the 256MB Rust API binary lean while using @xmtp/agent-sdk for verified
// XMTP direct messages. Enforces strict link-free anti-phishing validation.
//
// Required environment variables:
//   XMTP_WALLET_KEY     Hex private key of the verified TheSafe.st XMTP identity
//   XMTP_BRIDGE_SECRET  Shared Bearer token between safest-api and this bridge
// Optional environment variables:
//   XMTP_BRIDGE_HOST    Bind host (default 127.0.0.1)
//   XMTP_BRIDGE_PORT    Bind port (default 8787)
//   XMTP_ENV            XMTP network environment (default production)

import http from 'node:http';

const HOST = process.env.XMTP_BRIDGE_HOST || '127.0.0.1';
const PORT = Number.parseInt(process.env.XMTP_BRIDGE_PORT || '8787', 10);
const SECRET = process.env.XMTP_BRIDGE_SECRET || '';

const ETH_ADDR_RE = /^0x[0-9a-fA-F]{40}$/;
const LINK_RE = /(https?:\/\/|www\.|:\/\/|[a-zA-Z0-9]\.[a-zA-Z]{2,})/i;

function sendJson(res, status, payload) {
	const body = JSON.stringify(payload);
	res.writeHead(status, {
		'content-type': 'application/json; charset=utf-8',
		'content-length': Buffer.byteLength(body)
	});
	res.end(body);
}

async function readJsonBody(req) {
	const chunks = [];
	let total = 0;
	for await (const chunk of req) {
		total += chunk.length;
		if (total > 8192) throw new Error('payload too large');
		chunks.push(chunk);
	}
	return JSON.parse(Buffer.concat(chunks).toString('utf8'));
}

async function main() {
	if (!SECRET) {
		console.error('XMTP_BRIDGE_SECRET is required.');
		process.exit(1);
	}
	if (!process.env.XMTP_WALLET_KEY) {
		console.error('XMTP_WALLET_KEY is required.');
		process.exit(1);
	}

	const { Agent } = await import('@xmtp/agent-sdk');
	const agent = await Agent.createFromEnv();

	const server = http.createServer(async (req, res) => {
		if (req.method === 'GET' && req.url === '/health') {
			return sendJson(res, 200, { status: 'ok' });
		}
		if (req.method !== 'POST') {
			return sendJson(res, 405, { error: 'method not allowed' });
		}
		const auth = req.headers.authorization || '';
		if (auth !== `Bearer ${SECRET}`) {
			return sendJson(res, 401, { error: 'unauthorized' });
		}

		try {
			const payload = await readJsonBody(req);
			const recipient = typeof payload.recipient === 'string' ? payload.recipient.trim() : '';
			const message = typeof payload.message === 'string' ? payload.message.trim() : '';

			if (!ETH_ADDR_RE.test(recipient)) {
				return sendJson(res, 400, { error: 'invalid recipient address' });
			}
			if (!message || message.length > 200 || LINK_RE.test(message)) {
				return sendJson(res, 400, { error: 'message failed anti-phishing validation' });
			}

			const dm = await agent.conversations.newDmWithIdentifier({
				identifier: recipient.toLowerCase(),
				identifierKind: 'Ethereum'
			});
			await dm.sendText(message);
			return sendJson(res, 200, { sent: true });
		} catch (err) {
			const msg = err instanceof Error ? err.message : 'failed to dispatch xmtp message';
			return sendJson(res, 502, { error: msg });
		}
	});

	server.listen(PORT, HOST, () => {
		console.log(`TheSafe.st XMTP bridge listening on http://${HOST}:${PORT}`);
	});
}

main().catch((err) => {
	console.error(err instanceof Error ? err.message : String(err));
	process.exit(1);
});
