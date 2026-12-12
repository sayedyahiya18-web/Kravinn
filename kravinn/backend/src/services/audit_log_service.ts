import fs from 'fs';
import path from 'path';

export interface AuditLogEntry {
  request_id: string;
  agent_id: string;
  session_id: string;
  tool: string;
  action: string;
  created_at: string;
  decision?: 'allow' | 'reject';
  decision_at?: string;
  device_id?: string;
  execution_status: 'PENDING' | 'APPROVED' | 'REJECTED' | 'EXECUTING' | 'COMPLETED' | 'EXPIRED' | 'CANCELLED' | 'FAILED';
}

export class AuditLogService {
  private logFilePath: string;

  constructor(workspaceDir: string) {
    const logDir = path.join(workspaceDir, '.kravinn');
    if (!fs.existsSync(logDir)) {
      fs.mkdirSync(logDir, { recursive: true });
    }
    this.logFilePath = path.join(logDir, 'audit_log.json');
  }

  public recordEvent(entry: AuditLogEntry): void {
    try {
      let logs: AuditLogEntry[] = [];
      if (fs.existsSync(this.logFilePath)) {
        const raw = fs.readFileSync(this.logFilePath, 'utf-8');
        if (raw.trim()) {
          logs = JSON.parse(raw);
        }
      }
      const existingIdx = logs.findIndex(l => l.request_id === entry.request_id);
      if (existingIdx >= 0) {
        logs[existingIdx] = { ...logs[existingIdx], ...entry };
      } else {
        logs.push(entry);
      }
      fs.writeFileSync(this.logFilePath, JSON.stringify(logs, null, 2));
    } catch (e) {
      console.error('Failed to update audit log:', e);
    }
  }

  public getLogs(): AuditLogEntry[] {
    try {
      if (fs.existsSync(this.logFilePath)) {
        const raw = fs.readFileSync(this.logFilePath, 'utf-8');
        return JSON.parse(raw);
      }
    } catch (e) {}
    return [];
  }
}
