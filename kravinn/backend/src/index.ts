import express from 'express';
import cors from 'cors';
import { WebSocketServer, WebSocket } from 'ws';
import http from 'http';
import fs from 'fs';
import dotenv from 'dotenv';
import path from 'path';
import { DeepSeekAdapter } from './adapters/deepseek_adapter.js';
import { AgentApprovalRequest, AgentApprovalResponse } from './adapters/base_adapter.js';
import { AuditLogService, AuditLogEntry } from './services/audit_log_service.js';

dotenv.config();

const app = express();
const port = process.env.PORT || 4000;

app.use(cors());

const workspaceDir = path.resolve(process.cwd(), '..');
const auditLogService = new AuditLogService(workspaceDir);

// In-Memory Real-Time State Machine for Active Requests
interface ManagedRequest {
  request: AgentApprovalRequest;
  status: 'PENDING' | 'APPROVED' | 'REJECTED' | 'EXECUTING' | 'COMPLETED' | 'EXPIRED' | 'CANCELLED' | 'FAILED';
  decision?: 'allow' | 'reject';
  decision_at?: string;
  device_id?: string;
  resolver?: (resp: AgentApprovalResponse) => void;
}

const activeRequests: Map<string, ManagedRequest> = new Map();
const connectedClients: Set<WebSocket> = new Set();

app.get('/health', (_req, res) => {
  res.json({
    status: 'ok',
    service: 'Kravinn Real-Time AI Agent Gateway Engine',
    active_pending_count: Array.from(activeRequests.values()).filter(r => r.status === 'PENDING').length
  });
});

import { TokenTelemetryService, TelemetrySummary } from './services/token_telemetry_service.js';
import crypto from 'crypto';

import { MeteredUsageService } from './services/metered_usage_service.js';
import { createTokenMeterProxy } from './services/token_meter_proxy.js';

const tokenTelemetryService = new TokenTelemetryService(workspaceDir);
const meteredUsageService = new MeteredUsageService(workspaceDir);

// Agents that keep no usage log of their own are routed through here, so their
// spend is measured from the provider's own response. Mounted before the JSON
// body parser: the request body has to be forwarded byte for byte.
app.use(express.raw({ type: '*/*', limit: '64mb' }));
app.use(createTokenMeterProxy({ usage: meteredUsageService }));

tokenTelemetryService.useMeteredCalls(() => meteredUsageService.all());

// Everything past the proxy speaks JSON.
app.use((req, _res, next) => {
  if (Buffer.isBuffer(req.body) && req.body.length > 0) {
    const type = req.headers['content-type'] ?? '';
    if (type.includes('application/json')) {
      try {
        req.body = JSON.parse(req.body.toString('utf8'));
      } catch {
        req.body = {};
      }
    }
  } else if (Buffer.isBuffer(req.body)) {
    req.body = {};
  }
  next();
});


// Track the last broadcast fingerprint so clients are only woken when the
// numbers actually moved.
let lastTelemetryHash = '';

function hashSummary(summary: TelemetrySummary): string {
  return crypto.createHash('md5').update(JSON.stringify({
    input: summary.inputTokens,
    output: summary.outputTokens,
    write5m: summary.cacheWrite5mTokens,
    write1h: summary.cacheWrite1hTokens,
    read: summary.cacheReadTokens,
    cost: summary.estimatedCostUsd,
    sessions: summary.sessionCount,
    // A new prompt restarts the run counter before it has cost anything, so
    // the run boundary is part of the fingerprint too.
    runStart: summary.currentRun?.startedAt ?? null,
  })).digest('hex');
}

app.get('/api/audit-logs', (_req, res) => {
  res.json(auditLogService.getLogs());
});

/**
 * Live token telemetry.
 *
 * Scope it to one project with ?projectKey=<key> (the stable handle the desktop
 * sends to paired devices) or ?project=<folder name>. Without either, the
 * response covers every project the local agents have worked in.
 */
app.get('/api/token-telemetry', (req, res) => {
  const projectKey = typeof req.query.projectKey === 'string' ? req.query.projectKey : undefined;
  const projectName = typeof req.query.project === 'string' ? req.query.project : undefined;
  res.json(tokenTelemetryService.getSummary({ projectKey, projectName }));
});

/** The projects local agents have actually logged work against. */
app.get('/api/token-telemetry/projects', (_req, res) => {
  res.json({ projects: tokenTelemetryService.listProjects() });
});

// Broadcast telemetry update to all connected WebSocket clients
function broadcastTelemetry(summary: TelemetrySummary) {
  const payload = JSON.stringify({
    type: 'TOKEN_TELEMETRY_UPDATE',
    summary
  });
  for (const client of connectedClients) {
    if (client.readyState === WebSocket.OPEN) {
      client.send(payload);
    }
  }
}

app.post('/api/dev-test-approval', (req, res) => {
  const reqId = `test_${Date.now()}`;
  const testReq: AgentApprovalRequest = {
    request_id: reqId,
    session_id: 'session_dev_test',
    agent_id: 'dev_test_agent',
    tool: 'shell',
    command: req.body?.command || 'TEST_ONLY_COMMAND',
    timestamp: new Date().toISOString()
  };

  console.log(`[TEST PIPELINE] Triggering test event: ${reqId}`);
  dispatchApprovalRequest(testReq);
  res.json({ success: true, request_id: reqId, message: 'Test event dispatched through WebSocket engine' });
});

app.post('/api/approval-response', (req, res) => {
  const { request_id, decision, device_id } = req.body;
  if (!request_id || !decision) {
    res.status(400).json({ error: 'Missing request_id or decision' });
    return;
  }

  const target = activeRequests.get(request_id);
  if (target && target.status === 'PENDING') {
    target.status = decision === 'allow' ? 'APPROVED' : 'REJECTED';
    target.decision = decision;
    target.decision_at = new Date().toISOString();
    target.device_id = device_id || 'mobile_device_auth';

    auditLogService.recordEvent({
      request_id: target.request.request_id,
      agent_id: target.request.agent_id,
      session_id: target.request.session_id,
      tool: target.request.tool,
      action: target.request.command || 'Execute tool action',
      created_at: target.request.timestamp,
      decision: decision,
      decision_at: target.decision_at,
      device_id: target.device_id,
      execution_status: target.status
    });

    if (target.resolver) {
      target.resolver({
        request_id: request_id,
        decision: decision,
        timestamp: target.decision_at
      });
    }

    broadcastState();
    res.json({ success: true, request_id, decision, status: target.status });
  } else {
    res.json({ success: false, message: 'Request not found or already resolved' });
  }
});

const server = http.createServer(app);
const wss = new WebSocketServer({ server });

// Broadcast pending state list on new client connection or update
function broadcastState() {
  const pendingList = Array.from(activeRequests.values()).map(r => ({
    type: 'approval_required',
    request_id: r.request.request_id,
    session_id: r.request.session_id,
    agent_id: r.request.agent_id,
    tool: r.request.tool,
    command: r.request.command,
    timestamp: r.request.timestamp,
    status: r.status
  }));

  const payload = JSON.stringify({
    type: 'SYNC_PENDING_APPROVALS',
    requests: pendingList
  });

  for (const client of connectedClients) {
    if (client.readyState === WebSocket.OPEN) {
      client.send(payload);
    }
  }
}

// Function triggered when an agent requests approval
function dispatchApprovalRequest(req: AgentApprovalRequest): Promise<AgentApprovalResponse> {
  return new Promise((resolve) => {
    const managed: ManagedRequest = {
      request: req,
      status: 'PENDING',
      resolver: resolve
    };
    activeRequests.set(req.request_id, managed);

    // Record initial Audit Log
    auditLogService.recordEvent({
      request_id: req.request_id,
      agent_id: req.agent_id,
      session_id: req.session_id,
      tool: req.tool,
      action: req.command || 'Execute tool action',
      created_at: req.timestamp,
      execution_status: 'PENDING'
    });

    console.log(`[APPROVAL ENGINE] New Request ${req.request_id} from ${req.agent_id}: ${req.command}`);

    // Send immediate real-time event to mobile/web clients
    const eventPayload = JSON.stringify({
      type: 'approval_required',
      request_id: req.request_id,
      session_id: req.session_id,
      agent_id: req.agent_id,
      tool: req.tool,
      command: req.command,
      timestamp: req.timestamp
    });

    for (const client of connectedClients) {
      if (client.readyState === WebSocket.OPEN) {
        client.send(eventPayload);
      }
    }
  });
}

wss.on('connection', (ws) => {
  connectedClients.add(ws);
  console.log('[WEBSOCKET GATEWAY] Mobile/Web Client connected');

  // Immediately send initial connection frame, sync state, and send current telemetry
  ws.send(JSON.stringify({ type: 'CONNECTED', message: 'Connected to Kravinn Real-Time AI Agent Gateway' }));
  broadcastState();

  // Send initial telemetry snapshot to newly connected client
  try {
    const currentTelemetry = tokenTelemetryService.getSummary();
    ws.send(JSON.stringify({ type: 'TOKEN_TELEMETRY_UPDATE', summary: currentTelemetry }));
  } catch (e) {
    console.error('[TELEMETRY] Error sending initial telemetry:', e);
  }

  ws.on('message', (messageData) => {
    try {
      const data = JSON.parse(messageData.toString());

      if (data.type === 'approval_response') {
        const { request_id, decision, device_id } = data;
        const target = activeRequests.get(request_id);

        if (target && target.status === 'PENDING') {
          target.status = decision === 'allow' ? 'APPROVED' : 'REJECTED';
          target.decision = decision;
          target.decision_at = new Date().toISOString();
          target.device_id = device_id || 'mobile_device_auth';

          // Update Audit Log
          auditLogService.recordEvent({
            request_id: target.request.request_id,
            agent_id: target.request.agent_id,
            session_id: target.request.session_id,
            tool: target.request.tool,
            action: target.request.command || 'Execute tool action',
            created_at: target.request.timestamp,
            decision: decision,
            decision_at: target.decision_at,
            device_id: target.device_id,
            execution_status: target.status
          });

          console.log(`[APPROVAL ENGINE] Request ${request_id} decision: ${decision.toUpperCase()}`);

          // Resolve pending promise to release/cancel agent tool action
          if (target.resolver) {
            target.resolver({
              request_id: request_id,
              decision: decision,
              timestamp: target.decision_at
            });
          }

          // Broadcast resolution result event to all connected clients
          const responseEvent = JSON.stringify({
            type: 'approval_resolved',
            request_id: request_id,
            decision: decision,
            status: target.status
          });

          for (const client of connectedClients) {
            if (client.readyState === WebSocket.OPEN) {
              client.send(responseEvent);
            }
          }

          broadcastState();
        }
      }
    } catch (err) {
      console.error('Error handling WebSocket message:', err);
    }
  });

  ws.on('close', () => {
    connectedClients.delete(ws);
    console.log('[WEBSOCKET GATEWAY] Client disconnected');
  });
});

// Start DeepSeek Harness Agent Adapter
const deepSeekAdapter = new DeepSeekAdapter(workspaceDir);
deepSeekAdapter.startListening(dispatchApprovalRequest);

server.listen(port, () => {
  console.log(`Kravinn Gateway Server running on http://localhost:${port}`);
  console.log(`WebSocket Persistent Server live on ws://localhost:${port}`);
  console.log('Token Telemetry: watching Claude Code and Antigravity session logs');

  // Agents append to their session logs as they work, so the filesystem is the
  // event source: a write wakes the scanner, which reads only the new bytes and
  // broadcasts if the numbers moved. The slow tick is a safety net for
  // platforms where a watch event is missed, not the primary path.
  let pending: NodeJS.Timeout | null = null;

  const publishTelemetry = () => {
    try {
      const summary = tokenTelemetryService.getSummary();
      const currentHash = hashSummary(summary);
      if (currentHash === lastTelemetryHash) return;
      lastTelemetryHash = currentHash;
      broadcastTelemetry(summary);
      console.log(
        `[TELEMETRY] ${summary.totalTokens} tokens | $${summary.estimatedCostUsd} | ` +
        `${summary.projects.length} projects | ${summary.activeAgents.join(', ')}`
      );
    } catch (e) {
      console.error('[TELEMETRY] Scan error:', e);
    }
  };

  const scheduleTelemetryScan = () => {
    if (pending) return;
    pending = setTimeout(() => {
      pending = null;
      publishTelemetry();
    }, 400);
  };

  for (const root of tokenTelemetryService.watchRoots()) {
    try {
      fs.watch(root, { recursive: true }, scheduleTelemetryScan);
      console.log(`[TELEMETRY] Watching ${root}`);
    } catch (e) {
      console.error(`[TELEMETRY] Cannot watch ${root}, relying on periodic scan:`, e);
    }
  }

  publishTelemetry();
  setInterval(publishTelemetry, 15000);
});
