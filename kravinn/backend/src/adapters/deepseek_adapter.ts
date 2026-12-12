import fs from 'fs';
import path from 'path';
import { BaseAgentAdapter, AgentApprovalRequest, AgentApprovalResponse } from './base_adapter.js';

export class DeepSeekAdapter extends BaseAgentAdapter {
  public readonly name = 'DeepSeek Harness Adapter';
  public readonly agentId = 'deepseek_harness';
  private filePath: string;
  private timer: NodeJS.Timeout | null = null;
  private pendingResolvers: Map<string, (resp: AgentApprovalResponse) => void> = new Map();

  constructor(workspaceDir: string) {
    super();
    this.filePath = path.join(workspaceDir, '.dsh', 'pending_commands.json');
  }

  public startListening(onRequest: (req: AgentApprovalRequest) => Promise<AgentApprovalResponse>): void {
    this.timer = setInterval(async () => {
      if (!fs.existsSync(this.filePath)) return;
      try {
        const raw = fs.readFileSync(this.filePath, 'utf-8');
        if (!raw.trim()) return;
        const data = JSON.parse(raw);
        if (Array.isArray(data)) {
          for (const item of data) {
            if (item.status === 'PENDING' && !item.handled_by_adapter) {
              item.handled_by_adapter = true;
              const req: AgentApprovalRequest = {
                request_id: item.request_id || item.id || `req_${Date.now()}_${Math.floor(Math.random()*1000)}`,
                session_id: item.session_id || 'session_dsh_01',
                agent_id: this.agentId,
                tool: item.tool || 'Bash',
                command: item.command || item.action,
                timestamp: item.timestamp || new Date().toISOString()
              };

              console.log(`[AGENT] Tool request detected from real running agent`);
              console.log(`[AGENT] Tool: ${req.tool}`);
              console.log(`[AGENT] Command: ${req.command}`);
              console.log(`[KRAVINN] Approval request created: ${req.request_id}`);
              console.log(`[KRAVINN] Sending approval to mobile app`);

              // Write updated tag back to file
              fs.writeFileSync(this.filePath, JSON.stringify(data, null, 2));

              // Trigger real request flow asynchronously
              onRequest(req).then((response) => {
                console.log(`[MOBILE] Decision received: ${response.decision.toUpperCase()}`);
                console.log(`[KRAVINN] Forwarding approval verdict to agent connector`);
                this.updateFileStatus(req.request_id, response.decision);
                if (response.decision === 'allow') {
                  console.log(`[AGENT] Tool execution continuing: ${req.command}`);
                } else {
                  console.log(`[AGENT] Tool execution CANCELLED/REJECTED: ${req.command}`);
                }
              }).catch((err) => {
                console.error('Error processing approval for DeepSeek:', err);
              });
            }
          }
        }
      } catch (err) {
        // Soft catch file lock/parse errors
      }
    }, 1000);
  }

  private updateFileStatus(requestId: string, decision: 'allow' | 'reject') {
    if (!fs.existsSync(this.filePath)) return;
    try {
      const raw = fs.readFileSync(this.filePath, 'utf-8');
      const data = JSON.parse(raw);
      if (Array.isArray(data)) {
        const target = data.find((i: any) => i.request_id === requestId || i.id === requestId);
        if (target) {
          target.status = decision === 'allow' ? 'APPROVED' : 'REJECTED';
          target.decision = decision;
          target.decision_at = new Date().toISOString();
          fs.writeFileSync(this.filePath, JSON.stringify(data, null, 2));
        }
      }
    } catch (e) {
      console.error('Failed to write back decision to .dsh/pending_commands.json:', e);
    }
  }

  public stopListening(): void {
    if (this.timer) {
      clearInterval(this.timer);
      this.timer = null;
    }
  }
}
