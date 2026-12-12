export interface AgentApprovalRequest {
  request_id: string;
  session_id: string;
  agent_id: string;
  tool: string;
  command?: string;
  file?: string;
  arguments?: Record<string, any>;
  timestamp: string;
}

export interface AgentApprovalResponse {
  request_id: string;
  decision: 'allow' | 'reject';
  timestamp: string;
}

export abstract class BaseAgentAdapter {
  public abstract readonly name: string;
  public abstract readonly agentId: string;

  public abstract startListening(onRequest: (req: AgentApprovalRequest) => Promise<AgentApprovalResponse>): void;
  public abstract stopListening(): void;
}
