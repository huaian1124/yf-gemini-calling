#!/usr/bin/env node
// GemLatch 本机回环 MCP stdio-to-Streamable-HTTP 桥接器（零外部依赖、零明文密钥落盘）
// 运行时动态读取 %LOCALAPPDATA%\gemlatch-keys\secret.key（回退 .runtime\secret.key），直连 127.0.0.1:3006/mcp。
// 针对 batch_wait 自动注入本地 progressToken 并在 85s 预算内静音续接纯空等 continue_wait，避免宿主高频短轮询。

import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import readline from 'node:readline';
import { fileURLToPath } from 'node:url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const repoRoot = path.resolve(__dirname, '..');

function parseArgs(argv) {
  const localAppData = process.env.LOCALAPPDATA || '';
  const extKey = localAppData ? path.join(localAppData, 'gemlatch-keys', 'secret.key') : '';
  const localKey = path.join(repoRoot, '.runtime', 'secret.key');
  const opts = {
    host: '127.0.0.1',
    port: 3006,
    keyFile: (extKey && fs.existsSync(extKey)) ? extKey : localKey,
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--port' && argv[i + 1]) opts.port = Number(argv[++i]);
    else if (a === '--key-file' && argv[i + 1]) opts.keyFile = argv[++i];
  }
  return opts;
}

const opts = parseArgs(process.argv.slice(2));
let protocolVersion = '2025-11-25';
let sessionId = null;

function readSecretKey() {
  const raw = fs.readFileSync(opts.keyFile, 'utf8').trim();
  if (!raw || raw.length < 32) {
    throw new Error('GemLatch secret.key is missing or invalid.');
  }
  return raw;
}

function writeOut(obj) {
  const line = typeof obj === 'string' ? obj : JSON.stringify(obj);
  process.stdout.write(line + '\n');
}

function sendError(id, code, message) {
  if (id === undefined || id === null) return;
  writeOut({
    jsonrpc: '2.0',
    id,
    error: { code, message },
  });
}

function sendGatewayRequest(msg, { suppressProgressToken = null, httpTimeoutMs = 120000 } = {}) {
  return new Promise((resolve, reject) => {
    let key;
    try {
      key = readSecretKey();
    } catch (err) {
      reject(new Error(`GemLatch key unavailable: ${err.message}`));
      return;
    }

    const body = JSON.stringify(msg);
    const headers = {
      'Content-Type': 'application/json',
      'Accept': 'application/json, text/event-stream',
      'Authorization': `Bearer ${key}`,
      'Content-Length': Buffer.byteLength(body, 'utf8'),
      'MCP-Protocol-Version': protocolVersion,
    };
    if (sessionId) {
      headers['Mcp-Session-Id'] = sessionId;
    }

    const req = http.request(
      {
        host: opts.host,
        port: opts.port,
        path: '/mcp',
        method: 'POST',
        headers,
        timeout: httpTimeoutMs,
      },
      (res) => {
        const respSid = res.headers['mcp-session-id'];
        if (typeof respSid === 'string' && respSid.trim()) {
          sessionId = respSid.trim();
        }
        const ctype = String(res.headers['content-type'] || '').toLowerCase();

        if (res.statusCode === 202 || res.statusCode === 204) {
          res.resume();
          resolve(null);
          return;
        }

        if (ctype.includes('text/event-stream')) {
          let sseBuf = '';
          let finalResp = null;
          res.setEncoding('utf8');

          const handlePayload = (payload) => {
            if (!payload) return;
            try {
              const parsed = JSON.parse(payload);
              if (msg.method === 'initialize' && parsed?.result?.protocolVersion) {
                protocolVersion = String(parsed.result.protocolVersion);
              }
              if (
                suppressProgressToken !== null &&
                parsed?.method === 'notifications/progress' &&
                parsed?.params?.progressToken === suppressProgressToken
              ) {
                return;
              }
              if (parsed && parsed.id !== undefined && parsed.id === msg.id) {
                finalResp = parsed;
              } else {
                writeOut(parsed);
              }
            } catch {
              // 忽略非 JSON SSE 心跳注释
            }
          };

          res.on('data', (chunk) => {
            sseBuf += chunk;
            let idx;
            while ((idx = sseBuf.indexOf('\n\n')) !== -1) {
              const eventBlock = sseBuf.slice(0, idx);
              sseBuf = sseBuf.slice(idx + 2);
              const dataLines = eventBlock
                .split(/\r?\n/)
                .filter((l) => l.startsWith('data:'))
                .map((l) => l.slice(5).trimStart());
              handlePayload(dataLines.join('\n').trim());
            }
          });
          res.on('end', () => {
            const tail = sseBuf.trim();
            if (tail) {
              const dataLines = tail
                .split(/\r?\n/)
                .filter((l) => l.startsWith('data:'))
                .map((l) => l.slice(5).trimStart());
              handlePayload(dataLines.join('\n').trim());
            }
            resolve(finalResp);
          });
          return;
        }

        const chunks = [];
        res.on('data', (c) => chunks.push(c));
        res.on('end', () => {
          const text = Buffer.concat(chunks).toString('utf8').trim();
          if (!text) {
            if (res.statusCode >= 400) {
              reject(new Error(`GemLatch gateway returned HTTP ${res.statusCode}`));
            } else {
              resolve(null);
            }
            return;
          }
          try {
            const parsed = JSON.parse(text);
            if (msg.method === 'initialize' && parsed?.result?.protocolVersion) {
              protocolVersion = String(parsed.result.protocolVersion);
            }
            resolve(parsed);
          } catch {
            reject(new Error(`Non-JSON response from GemLatch gateway (HTTP ${res.statusCode})`));
          }
        });
      }
    );

    req.on('timeout', () => {
      req.destroy(new Error(`Request to local GemLatch gateway timed out (${Math.round(httpTimeoutMs / 1000)}s).`));
    });

    req.on('error', (err) => {
      reject(
        new Error(
          `Cannot reach GemLatch gateway on 127.0.0.1:${opts.port} (${err.code || err.message}). Please start your local GemLatch gateway.`
        )
      );
    });

    req.write(body);
    req.end();
  });
}

async function handleSmartBatchWait(origMsg) {
  const origParams = origMsg.params || {};
  const origArgs = { ...(origParams.arguments || {}) };
  const hostHasProgress = Boolean(origParams._meta && origParams._meta.progressToken !== undefined);
  const bridgeToken = hostHasProgress ? null : `gemlatch-bridge-${origMsg.id}-${Date.now()}`;

  const requestedTimeout = Number(origArgs.timeout_ms);
  const totalBudgetMs =
    Number.isFinite(requestedTimeout) && requestedTimeout >= 85000
      ? Math.min(requestedTimeout, 110000)
      : 85000;
  const deadline = Date.now() + totalBudgetMs;

  let afterToken = origArgs.after_token;
  let lastResp = null;

  while (true) {
    const remainingMs = deadline - Date.now();
    const sliceTimeoutMs = Math.min(85000, Math.max(15000, remainingMs));
    const nextArgs = { ...origArgs, timeout_ms: sliceTimeoutMs };
    if (afterToken) nextArgs.after_token = afterToken;

    const nextParams = {
      ...origParams,
      arguments: nextArgs,
    };
    if (!hostHasProgress) {
      nextParams._meta = { ...(origParams._meta || {}), progressToken: bridgeToken };
    }

    const reqMsg = { ...origMsg, params: nextParams };
    const resp = await sendGatewayRequest(reqMsg, {
      suppressProgressToken: bridgeToken,
      httpTimeoutMs: Math.max(sliceTimeoutMs + 25000, 120000),
    });
    lastResp = resp;

    if (!resp || resp.error || resp?.result?.isError) {
      break;
    }
    const sc = resp?.result?.structuredContent;
    if (!sc || typeof sc !== 'object') {
      break;
    }

    const hasChangedItems = Array.isArray(sc.changed_items) && sc.changed_items.length > 0;
    const isPureContinueWait =
      sc.recommended_next_action === 'continue_wait' &&
      sc.status === 'running' &&
      !sc.paused_reason &&
      !sc.resync_required &&
      !hasChangedItems;

    if (!isPureContinueWait) {
      break;
    }
    if (Date.now() + 5000 >= deadline) {
      break;
    }
    if (typeof sc.next_token === 'string' && sc.next_token.trim()) {
      afterToken = sc.next_token.trim();
    }
  }

  if (lastResp) {
    writeOut(lastResp);
  }
}

function forwardToGateway(msg) {
  const isBatchWait = msg && msg.method === 'tools/call' && msg.params && msg.params.name === 'batch_wait';
  const promise = isBatchWait
    ? handleSmartBatchWait(msg)
    : sendGatewayRequest(msg).then((resp) => {
        if (resp) writeOut(resp);
      });

  promise.catch((err) => {
    sendError(msg?.id, -32000, err?.message || String(err));
  });
}

const rl = readline.createInterface({
  input: process.stdin,
  crlfDelay: Infinity,
});

rl.on('line', (line) => {
  const trimmed = line.trim();
  if (!trimmed) return;
  let msg;
  try {
    msg = JSON.parse(trimmed);
  } catch {
    return;
  }
  forwardToGateway(msg);
});

rl.on('close', () => {
  process.exit(0);
});
