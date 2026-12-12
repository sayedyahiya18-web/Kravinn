import { BaseAgentAdapter, AgentApprovalRequest, AgentApprovalResponse } from './base_adapter.js';

export class ClaudeAdapter extends BaseAgentAdapter {
  public readonly name = 'Claude Desktop / CLI Adapter';
  public readonly agentId = 'claude_agent';
  private pendingRequests: Map<string, (resp: AgentApprovalResponse) => void> = new Map();

  public startListening(_onRequest: (req: AgentApprovalRequest) => Promise<AgentApprovalResponse>): void {
    // Listens on stdin/IPC socket for tool calls from Claude CLI/Desktop extension
  }

  public interceptToolCall(req: AgentApprovalRequest, onRequest: (req: AgentApprovalRequest) => Promise<AgentApprovalResponse>): Promise<AgentApprovalResponse> {
    return onRequest(req);
  }

  public stopListening(): void {}
}

export class CodexAdapter extends BaseAgentAdapter {
  public readonly name = 'Codex Agent Adapter';
  public readonly agentId = 'codex_agent';

  public startListening(_onRequest: (req: AgentApprovalRequest) => Promise<AgentApprovalResponse>): void {
    // Intercepts tool calls from Codex environment
  }

  public stopListening(): void {}
}
