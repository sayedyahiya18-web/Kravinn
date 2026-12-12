import React, { useState } from 'react';
import {
  User,
  ShieldCheck,
  Bell,
  Palette,
  Wifi,
  HelpCircle,
  LogOut,
  ChevronRight,
  Search,
  Check,
  Smartphone,
  Monitor,
  Key,
  Lock,
  FileText,
  Info,
  Shield,
  Activity,
  X,
} from 'lucide-react';
import { playClickSound, playSlimeSound } from '../utils/sound';

interface SettingItem {
  id: string;
  title: string;
  subtitle: string;
  type: 'navigation' | 'toggle' | 'select' | 'badge';
  value?: string | boolean;
  icon?: React.ElementType;
}

interface SettingCategory {
  id: string;
  category: string;
  icon: React.ElementType;
  items: SettingItem[];
}

export const SettingsSection: React.FC = () => {
  const [searchQuery, setSearchQuery] = useState<string>('');
  const [activeModalItem, setActiveModalItem] = useState<SettingItem | null>(null);

  // Settings State Management
  const [settingsState, setSettingsState] = useState<{ [key: string]: any }>({
    pushNotifications: true,
    projectAlerts: true,
    quietHours: '22:00 – 07:00',
    theme: 'Dark Glass',
    accentColor: '#3b82f6',
    haptics: true,
    personalName: 'Developer',
    personalEmail: 'dev@kravinn.io',
    personalRole: 'Lead Systems Architect',
    subscriptionTier: 'Enterprise Tier',
    mfaEnabled: true,
    telemetrySharing: false,
    quietHoursEnabled: true,
  });

  const handleToggle = (id: string) => {
    playClickSound();
    setSettingsState((prev) => ({
      ...prev,
      [id]: !prev[id],
    }));
  };

  const handleSelect = (id: string, value: any) => {
    playSlimeSound();
    setSettingsState((prev) => ({
      ...prev,
      [id]: value,
    }));
  };

  const categories: SettingCategory[] = [
    {
      id: 'profile',
      category: 'Profile',
      icon: User,
      items: [
        {
          id: 'personalInfo',
          title: 'Personal information',
          subtitle: `${settingsState.personalName} • ${settingsState.personalEmail}`,
          type: 'navigation',
        },
        {
          id: 'account',
          title: 'Account',
          subtitle: 'Security credentials and API tokens',
          type: 'navigation',
        },
        {
          id: 'subscription',
          title: 'Subscription',
          subtitle: settingsState.subscriptionTier,
          type: 'badge',
          value: 'ACTIVE',
        },
      ],
    },
    {
      id: 'notifications',
      category: 'Notifications',
      icon: Bell,
      items: [
        {
          id: 'pushNotifications',
          title: 'Push notifications',
          subtitle: 'Instant agent execution and approval alerts',
          type: 'toggle',
          value: settingsState.pushNotifications,
        },
        {
          id: 'projectAlerts',
          title: 'Project alerts',
          subtitle: 'Critical telemetry and blocker detection',
          type: 'toggle',
          value: settingsState.projectAlerts,
        },
        {
          id: 'quietHours',
          title: 'Quiet hours',
          subtitle: settingsState.quietHoursEnabled ? settingsState.quietHours : 'Disabled',
          type: 'navigation',
        },
      ],
    },
    {
      id: 'appearance',
      category: 'Appearance',
      icon: Palette,
      items: [
        {
          id: 'theme',
          title: 'Theme',
          subtitle: settingsState.theme,
          type: 'navigation',
        },
        {
          id: 'accentColor',
          title: 'Accent color',
          subtitle: 'Interface highlights and glows',
          type: 'navigation',
        },
        {
          id: 'haptics',
          title: 'Haptics & Audio',
          subtitle: 'Tactile interaction sound effects',
          type: 'toggle',
          value: settingsState.haptics,
        },
      ],
    },
    {
      id: 'connections',
      category: 'Connections',
      icon: Wifi,
      items: [
        {
          id: 'connectedAgents',
          title: 'Connected agents',
          subtitle: '1 Active • Antigravity Agent',
          type: 'navigation',
        },
        {
          id: 'connectedComputers',
          title: 'Connected computers',
          subtitle: '1 Device • CLI Bridge Daemon',
          type: 'navigation',
        },
        {
          id: 'activeSessions',
          title: 'Active sessions',
          subtitle: 'Current browser session verified',
          type: 'navigation',
        },
      ],
    },
    {
      id: 'privacy',
      category: 'Privacy & Security',
      icon: ShieldCheck,
      items: [
        {
          id: 'security',
          title: 'Security',
          subtitle: 'Two-factor authentication & encryption keys',
          type: 'navigation',
        },
        {
          id: 'permissions',
          title: 'Permissions',
          subtitle: 'Terminal execution & file system scope',
          type: 'navigation',
        },
        {
          id: 'dataPrivacy',
          title: 'Data & privacy',
          subtitle: 'Workspace telemetry retention policies',
          type: 'navigation',
        },
      ],
    },
    {
      id: 'help',
      category: 'Help & About',
      icon: HelpCircle,
      items: [
        {
          id: 'helpCenter',
          title: 'Help center',
          subtitle: 'Documentation, API guides & tutorials',
          type: 'navigation',
        },
        {
          id: 'sendFeedback',
          title: 'Send feedback',
          subtitle: 'Submit feature requests or system diagnostics',
          type: 'navigation',
        },
        {
          id: 'about',
          title: 'About Kravinn',
          subtitle: 'v2.4.0 • Real-Time Observability Engine',
          type: 'navigation',
        },
      ],
    },
  ];

  // Search Filtering
  const filteredCategories = categories
    .map((cat) => ({
      ...cat,
      items: cat.items.filter(
        (item) =>
          item.title.toLowerCase().includes(searchQuery.toLowerCase()) ||
          item.subtitle.toLowerCase().includes(searchQuery.toLowerCase()) ||
          cat.category.toLowerCase().includes(searchQuery.toLowerCase())
      ),
    }))
    .filter((cat) => cat.items.length > 0);

  const handleItemClick = (item: SettingItem) => {
    playClickSound();
    if (item.type === 'toggle') {
      handleToggle(item.id);
    } else {
      setActiveModalItem(item);
    }
  };

  return (
    <section className="settings-section-container">
      {/* Mobile-First Centered Container */}
      <div className="settings-mobile-wrapper">
        {/* Header */}
        <div className="settings-header-block">
          <h1 className="settings-main-title">Settings</h1>
          <p className="settings-main-subtitle">
            Configure system preferences, agent security, and workspace themes.
          </p>

          {/* Search Bar */}
          <div className="settings-search-wrapper">
            <Search size={15} className="settings-search-icon" />
            <input
              type="text"
              className="settings-search-input font-mono"
              placeholder="Search settings..."
              value={searchQuery}
              onChange={(e) => setSearchQuery(e.target.value)}
            />
            {searchQuery && (
              <button
                type="button"
                className="settings-search-clear"
                onClick={() => {
                  playClickSound();
                  setSearchQuery('');
                }}
              >
                <X size={14} />
              </button>
            )}
          </div>
        </div>

        {/* Categories List */}
        <div className="settings-categories-list">
          {filteredCategories.map((cat) => {
            const CategoryIcon = cat.icon;
            return (
              <div key={cat.id} className="settings-group-card">
                {/* Group Header */}
                <div className="settings-group-header">
                  <CategoryIcon size={16} className="settings-group-icon" />
                  <span className="settings-group-title">{cat.category}</span>
                </div>

                {/* Group Items */}
                <div className="settings-group-items">
                  {cat.items.map((item, idx) => (
                    <div
                      key={item.id}
                      className={`settings-item-row ${
                        idx < cat.items.length - 1 ? 'has-divider' : ''
                      }`}
                      onClick={() => handleItemClick(item)}
                    >
                      <div className="settings-item-info">
                        <span className="settings-item-title">{item.title}</span>
                        <span className="settings-item-subtitle font-mono">{item.subtitle}</span>
                      </div>

                      <div className="settings-item-action">
                        {item.type === 'toggle' ? (
                          <div
                            className={`settings-toggle-switch ${
                              item.value ? 'active' : ''
                            }`}
                          >
                            <div className="toggle-thumb"></div>
                          </div>
                        ) : item.type === 'badge' ? (
                          <div className="settings-badge-row">
                            <span className="settings-status-badge">{item.value}</span>
                            <ChevronRight size={16} className="settings-chevron-icon" />
                          </div>
                        ) : (
                          <ChevronRight size={16} className="settings-chevron-icon" />
                        )}
                      </div>
                    </div>
                  ))}
                </div>
              </div>
            );
          })}

          {filteredCategories.length === 0 && (
            <div className="settings-empty-results">
              <Search size={28} className="empty-search-icon" />
              <p className="empty-title">No settings match "{searchQuery}"</p>
              <p className="empty-subtext">Try searching for keywords like profile, theme, or security.</p>
            </div>
          )}
        </div>

        {/* Subtly Separated Sign Out Button at Bottom */}
        <div className="settings-signout-wrapper">
          <button
            type="button"
            className="settings-signout-btn"
            onClick={() => {
              playClickSound();
              setActiveModalItem({
                id: 'signout',
                title: 'Sign Out',
                subtitle: 'Terminate active session and return to authentication screen',
                type: 'navigation',
              });
            }}
          >
            <LogOut size={16} className="signout-icon" />
            <span>Sign Out</span>
          </button>
        </div>
      </div>

      {/* Modal / Detail Drawer for Interactive Setting Configuration */}
      {activeModalItem && (
        <div className="settings-modal-overlay" onClick={() => setActiveModalItem(null)}>
          <div
            className="settings-modal-card"
            onClick={(e) => e.stopPropagation()}
          >
            {/* Modal Header */}
            <div className="settings-modal-header">
              <div className="modal-header-title-block">
                <h3 className="settings-modal-title">{activeModalItem.title}</h3>
                <p className="settings-modal-subtitle font-mono">{activeModalItem.subtitle}</p>
              </div>
              <button
                type="button"
                className="settings-modal-close"
                onClick={() => {
                  playClickSound();
                  setActiveModalItem(null);
                }}
              >
                <X size={18} />
              </button>
            </div>

            {/* Modal Content Body Based on Setting ID */}
            <div className="settings-modal-body">
              {activeModalItem.id === 'personalInfo' && (
                <div className="modal-form-stack">
                  <div className="form-group">
                    <label className="form-label font-mono">FULL NAME</label>
                    <input
                      type="text"
                      className="form-input"
                      value={settingsState.personalName}
                      onChange={(e) => handleSelect('personalName', e.target.value)}
                    />
                  </div>
                  <div className="form-group">
                    <label className="form-label font-mono">EMAIL ADDRESS</label>
                    <input
                      type="email"
                      className="form-input"
                      value={settingsState.personalEmail}
                      onChange={(e) => handleSelect('personalEmail', e.target.value)}
                    />
                  </div>
                  <div className="form-group">
                    <label className="form-label font-mono">ROLE / TITLE</label>
                    <input
                      type="text"
                      className="form-input"
                      value={settingsState.personalRole}
                      onChange={(e) => handleSelect('personalRole', e.target.value)}
                    />
                  </div>
                </div>
              )}

              {activeModalItem.id === 'account' && (
                <div className="modal-info-stack">
                  <div className="info-row">
                    <Key size={16} className="info-icon" />
                    <div className="info-text">
                      <span className="info-heading">API Access Key</span>
                      <span className="info-val font-mono">kr_live_9942a8f...892e</span>
                    </div>
                  </div>
                  <div className="info-row">
                    <Lock size={16} className="info-icon" />
                    <div className="info-text">
                      <span className="info-heading">Multi-Factor Authentication</span>
                      <span className="info-val font-mono">Hardware Security Key • Enabled</span>
                    </div>
                  </div>
                </div>
              )}

              {activeModalItem.id === 'subscription' && (
                <div className="modal-subscription-card">
                  <div className="sub-badge-row">
                    <span className="sub-plan-name">Enterprise Edition</span>
                    <span className="sub-pill">ACTIVE</span>
                  </div>
                  <p className="sub-desc">
                    Includes unlimited real-time telemetry streaming, multi-agent workspace synchronization, and custom execution policies.
                  </p>
                  <div className="sub-stats-grid font-mono">
                    <div className="stat-box">
                      <span className="stat-num">Unlimited</span>
                      <span className="stat-label">AGENT BRIDGES</span>
                    </div>
                    <div className="stat-box">
                      <span className="stat-num">100ms</span>
                      <span className="stat-label">LATENCY SLA</span>
                    </div>
                  </div>
                </div>
              )}

              {activeModalItem.id === 'quietHours' && (
                <div className="modal-form-stack">
                  <div className="form-group">
                    <label className="form-label font-mono">QUIET HOURS SCHEDULE</label>
                    <div className="options-grid">
                      {['22:00 – 07:00', '23:00 – 08:00', 'Disabled'].map((schedule) => (
                        <button
                          key={schedule}
                          type="button"
                          className={`option-btn ${
                            settingsState.quietHours === schedule ? 'active' : ''
                          }`}
                          onClick={() => handleSelect('quietHours', schedule)}
                        >
                          <span>{schedule}</span>
                          {settingsState.quietHours === schedule && <Check size={14} />}
                        </button>
                      ))}
                    </div>
                  </div>
                </div>
              )}

              {activeModalItem.id === 'theme' && (
                <div className="modal-form-stack">
                  <label className="form-label font-mono">SELECT THEME</label>
                  <div className="options-grid">
                    {[
                      { name: 'Dark Glass', desc: 'Deep violet backdrop blur' },
                      { name: 'OLED Black', desc: 'Pure true-black contrast' },
                      { name: 'System Default', desc: 'Synchronized with OS' },
                    ].map((t) => (
                      <button
                        key={t.name}
                        type="button"
                        className={`option-btn ${
                          settingsState.theme === t.name ? 'active' : ''
                        }`}
                        onClick={() => handleSelect('theme', t.name)}
                      >
                        <div className="option-text-stack">
                          <span className="option-name">{t.name}</span>
                          <span className="option-desc font-mono">{t.desc}</span>
                        </div>
                        {settingsState.theme === t.name && <Check size={16} />}
                      </button>
                    ))}
                  </div>
                </div>
              )}

              {activeModalItem.id === 'accentColor' && (
                <div className="modal-form-stack">
                  <label className="form-label font-mono">CHOOSE ACCENT HIGHLIGHT</label>
                  <div className="color-pills-row">
                    {[
                      { name: 'Electric Blue', hex: '#3b82f6' },
                      { name: 'Emerald Neon', hex: '#10b981' },
                      { name: 'Violet Pulse', hex: '#8b5cf6' },
                      { name: 'Cyan Glow', hex: '#06b6d4' },
                    ].map((c) => (
                      <button
                        key={c.name}
                        type="button"
                        className={`color-pill-btn ${
                          settingsState.accentColor === c.hex ? 'active' : ''
                        }`}
                        style={{ backgroundColor: c.hex }}
                        onClick={() => handleSelect('accentColor', c.hex)}
                      >
                        {settingsState.accentColor === c.hex && <Check size={16} className="color-check" />}
                      </button>
                    ))}
                  </div>
                </div>
              )}

              {activeModalItem.id === 'connectedAgents' && (
                <div className="modal-connections-list font-mono">
                  <div className="conn-item">
                    <Activity size={16} className="conn-icon active" />
                    <div className="conn-info">
                      <span className="conn-title">Antigravity Agent</span>
                      <span className="conn-status">STATUS: ONLINE • WS LINKED</span>
                    </div>
                  </div>
                </div>
              )}

              {activeModalItem.id === 'connectedComputers' && (
                <div className="modal-connections-list font-mono">
                  <div className="conn-item">
                    <Monitor size={16} className="conn-icon active" />
                    <div className="conn-info">
                      <span className="conn-title">Local Workstation</span>
                      <span className="conn-status">CLI BRIDGE DAEMON • PID 19482</span>
                    </div>
                  </div>
                </div>
              )}

              {activeModalItem.id === 'activeSessions' && (
                <div className="modal-connections-list font-mono">
                  <div className="conn-item">
                    <Smartphone size={16} className="conn-icon active" />
                    <div className="conn-info">
                      <span className="conn-title">Current Web App Session</span>
                      <span className="conn-status">IP: 127.0.0.1 • AUTHENTICATED</span>
                    </div>
                  </div>
                </div>
              )}

              {activeModalItem.id === 'security' && (
                <div className="modal-info-stack font-mono">
                  <div className="info-row">
                    <Shield size={16} className="info-icon" />
                    <div className="info-text">
                      <span className="info-heading">Payload Verification</span>
                      <span className="info-val">SHA-256 HMAC Signatures Active</span>
                    </div>
                  </div>
                </div>
              )}

              {activeModalItem.id === 'permissions' && (
                <div className="modal-info-stack font-mono">
                  <div className="info-row">
                    <Lock size={16} className="info-icon" />
                    <div className="info-text">
                      <span className="info-heading">Terminal Command Mode</span>
                      <span className="info-val">Strict Interactive User Approval Required</span>
                    </div>
                  </div>
                </div>
              )}

              {activeModalItem.id === 'dataPrivacy' && (
                <div className="modal-info-stack font-mono">
                  <div className="info-row">
                    <FileText size={16} className="info-icon" />
                    <div className="info-text">
                      <span className="info-heading">Local In-Memory Telemetry</span>
                      <span className="info-val">Zero Cloud Storage • Local Sandbox</span>
                    </div>
                  </div>
                </div>
              )}

              {activeModalItem.id === 'helpCenter' && (
                <div className="modal-info-stack">
                  <div className="info-row">
                    <HelpCircle size={16} className="info-icon" />
                    <div className="info-text">
                      <span className="info-heading">Kravinn Architecture Guide</span>
                      <span className="info-val font-mono">docs.kravinn.io/guides</span>
                    </div>
                  </div>
                </div>
              )}

              {activeModalItem.id === 'sendFeedback' && (
                <div className="modal-form-stack">
                  <div className="form-group">
                    <label className="form-label font-mono">FEEDBACK & SYSTEM DIAGNOSTICS</label>
                    <textarea
                      className="form-textarea"
                      rows={4}
                      placeholder="Describe issue or suggestion..."
                    ></textarea>
                  </div>
                </div>
              )}

              {activeModalItem.id === 'about' && (
                <div className="modal-info-stack font-mono">
                  <div className="info-row">
                    <Info size={16} className="info-icon" />
                    <div className="info-text">
                      <span className="info-heading">Kravinn Real-Time Observability Engine</span>
                      <span className="info-val">Version 2.4.0 (Build 8821)</span>
                    </div>
                  </div>
                </div>
              )}

              {activeModalItem.id === 'signout' && (
                <div className="modal-signout-confirm">
                  <p className="signout-warn-text">
                    Are you sure you want to sign out? Active WebSocket bridge telemetry connections will be paused.
                  </p>
                </div>
              )}
            </div>

            {/* Modal Footer Actions */}
            <div className="settings-modal-footer">
              {activeModalItem.id === 'signout' ? (
                <>
                  <button
                    type="button"
                    className="modal-cancel-btn"
                    onClick={() => setActiveModalItem(null)}
                  >
                    Cancel
                  </button>
                  <button
                    type="button"
                    className="modal-danger-btn"
                    onClick={() => {
                      playClickSound();
                      setActiveModalItem(null);
                      alert('Session terminated.');
                    }}
                  >
                    Confirm Sign Out
                  </button>
                </>
              ) : (
                <button
                  type="button"
                  className="modal-save-btn"
                  onClick={() => {
                    playSlimeSound();
                    setActiveModalItem(null);
                  }}
                >
                  <span>Done</span>
                </button>
              )}
            </div>
          </div>
        </div>
      )}
    </section>
  );
};
