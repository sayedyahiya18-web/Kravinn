import React, { useState } from 'react';
import { X, ShieldCheck, Zap, Bell, CheckCircle2 } from 'lucide-react';
import { playClickSound, playSlimeSound } from '../utils/sound';

interface DetailInfo {
  title: string;
  category: string;
  description: string;
  details: string[];
  icon: React.ReactNode;
}

export const HomeSection: React.FC = () => {
  const [activeDetail, setActiveDetail] = useState<DetailInfo | null>(null);

  const stepDetails: Record<number, DetailInfo> = {
    1: {
      title: '01. Create & Pair',
      category: 'AGENT SETUP PROTOCOL',
      description: 'Create a project workspace in seconds and pair your favorite AI CLI or IDE extension via dual WebSocket gateway.',
      details: [
        'Zero code modification required: Kravinn runs as a background process daemon via WebSocket.',
        'Supports Antigravity, Claude Code, Cursor, Windsurf, Aider, and custom agent integrations.',
        'Generates secure 6-digit pairing codes that automatically expire after pairing.',
        'Establishes bidirectional telemetry stream without interrupting local agent file ops.'
      ],
      icon: <Zap className="modal-header-icon" size={20} />
    },
    2: {
      title: '02. Autonomous Execution',
      category: 'SILENT TELEMETRY ENGINE',
      description: 'Your AI agents build locally while Kravinn silently monitors progress and distills raw filesystem activity into health metrics.',
      details: [
        'Tracks file diffs, code line velocity, module changes, and terminal command logs in real time.',
        'Computes evidence-based project progress instead of relying on manual status updates.',
        'Filters out noise and raw logs to keep dashboard views clean and actionable.',
        'Maintains high-performance telemetry processing with negligible local CPU overhead.'
      ],
      icon: <ShieldCheck className="modal-header-icon" size={20} />
    },
    3: {
      title: '03. Step Away',
      category: 'MOBILE OBSERVABILITY',
      description: 'Leave your desk with full peace of mind. Open Kravinn on mobile or any browser to stay up-to-date instantly.',
      details: [
        'Real-time WebSocket streaming pushes immediate state changes directly to your device.',
        'Clean, responsive mobile UI optimized for quick status checks on the go.',
        'Live indicator lights confirm active WebSocket telemetry connection status.',
        'Provides real-time milestone tracking without needing terminal SSH access.'
      ],
      icon: <CheckCircle2 className="modal-header-icon" size={20} />
    },
    4: {
      title: '04. Intervene Only When Needed',
      category: 'SMART ALERT ENGINE',
      description: 'Kravinn remains silent while work flows smoothly, alerting you only when critical blocker events require human intervention.',
      details: [
        'Intelligent anomaly detection identifies stalled loops, file write deadlocks, or prompt conflicts.',
        'Contextual alerts detail the exact file and blocker reason so you can step in fast.',
        'Eliminates constant notification fatigue by highlighting only true blockages.',
        'Saves human developer time while granting complete oversight.'
      ],
      icon: <Bell className="modal-header-icon" size={20} />
    }
  };

  const alertPillDetails: Record<string, DetailInfo> = {
    'Agent Blockers': {
      title: 'Agent Blockers',
      category: 'ANOMALY DETECTOR',
      description: 'Monitors when an agent encounters unexpected file permission errors, missing API keys, or broken dependency installs.',
      details: [
        'Triggers immediate push notice when agent halts execution due to errors.',
        'Captures stdout/stderr error trace snippets for instant review.',
        'Suggests resolution steps to resume automated progress.'
      ],
      icon: <Bell size={20} />
    },
    'Stalled Agents': {
      title: 'Stalled Agents',
      category: 'VELOCITY MONITOR',
      description: 'Detects when an active agent session stops producing file diffs or terminal activity for over 3 minutes.',
      details: [
        'Differentiates long LLM reasoning times from hung process loops.',
        'Provides instant ping diagnostics for connected agent sessions.',
        'Helps prevent wasted token consumption on frozen tasks.'
      ],
      icon: <Zap size={20} />
    },
    'Decision Conflicts': {
      title: 'Decision Conflicts',
      category: 'ARCHITECTURAL GUARD',
      description: 'Identifies when agent file changes conflict with key project boundaries or existing schema definitions.',
      details: [
        'Scans git diffs against project baseline schemas.',
        'Highlights potential breaking API changes early in execution.',
        'Allows one-click intervention to adjust agent directions.'
      ],
      icon: <ShieldCheck size={20} />
    },
    'Milestones Verified': {
      title: 'Milestones Verified',
      category: 'EVIDENCE ENGINE',
      description: 'Validates that planned project milestones have passed automated checks and structural validation.',
      details: [
        'Compares agent code outputs with project goals.',
        'Automatically recalculates project progress percentage.',
        'Logs verifiable evidence into Kravinn long-term memory.'
      ],
      icon: <CheckCircle2 size={20} />
    }
  };

  const handleOpenDetail = (info: DetailInfo, e?: React.MouseEvent) => {
    if (e) e.stopPropagation();
    playSlimeSound();
    setActiveDetail(info);
  };

  return (
    <section className="home-section-container">
      {/* Hero Section */}
      <div className="home-hero-wrapper">
        <h1 className="hero-tagline">
          <span className="hero-line hero-line-left">
            <span className="hero-cursive-word">Work</span> keeps moving
          </span>
          <span className="hero-line hero-line-right">
            <span className="hero-tagline-accent">So can you</span>
          </span>
        </h1>
        <div className="hero-description-block">
          <p className="hero-description-text">
            Your AI keeps building while you keep moving.
          </p>
          <p className="hero-description-text">
            Track every project, understand every agent, and stay informed from anywhere on&nbsp;&nbsp;<span className="desc-highlight">mobile</span>.
          </p>
        </div>
      </div>

      {/* How It Works Section */}
      <div className="how-it-works-container">
        <div className="how-header-block">
          <span className="section-eyebrow">WORKFLOW</span>
          <h2 className="how-title">How Kravinn Works</h2>
        </div>

        <div className="how-steps-grid">
          {[1, 2, 3, 4].map((stepNum) => {
            const detail = stepDetails[stepNum];
            return (
              <div
                key={stepNum}
                className="how-step-card interactive-card"
                onClick={() => handleOpenDetail(detail)}
              >
                <div className="step-number">0{stepNum}</div>
                <h3 className="step-title">{detail.title.split('. ')[1]}</h3>
                <p className="step-description">{detail.description}</p>
                {stepNum === 4 && (
                  <div className="alert-pills-list">
                    {Object.keys(alertPillDetails).map((pillName) => (
                      <span
                        key={pillName}
                        className="alert-pill interactive-pill"
                        onClick={(e) => handleOpenDetail(alertPillDetails[pillName], e)}
                      >
                        {pillName}
                      </span>
                    ))}
                  </div>
                )}
              </div>
            );
          })}
        </div>
      </div>

      {/* Detailed Explanation Modal */}
      {activeDetail && (
        <div
          className="premium-modal-backdrop"
          onClick={() => {
            playClickSound();
            setActiveDetail(null);
          }}
        >
          <div
            className="premium-glass-modal detail-explanation-modal"
            onClick={(e) => e.stopPropagation()}
          >
            <div className="modal-top-row">
              <div className="modal-header-badge-group">
                <span className="modal-category-tag">{activeDetail.category}</span>
                <h2 className="modal-heading">{activeDetail.title}</h2>
              </div>
              <button
                type="button"
                className="modal-close-icon-btn"
                onClick={() => {
                  playClickSound();
                  setActiveDetail(null);
                }}
                aria-label="Close modal"
              >
                <X size={18} />
              </button>
            </div>

            <div className="modal-explanation-body">
              <p className="modal-lead-desc">{activeDetail.description}</p>
              
              <div className="modal-breakdown-section">
                <span className="section-label">HOW IT WORKS IN KRAVINN</span>
                <ul className="modal-feature-list">
                  {activeDetail.details.map((point, idx) => (
                    <li key={idx} className="modal-feature-item">
                      <CheckCircle2 size={16} className="feature-check-icon" />
                      <span>{point}</span>
                    </li>
                  ))}
                </ul>
              </div>
            </div>
          </div>
        </div>
      )}
    </section>
  );
};

