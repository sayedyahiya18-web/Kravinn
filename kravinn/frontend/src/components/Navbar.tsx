import React, { useState } from 'react';
import { Home, FolderKanban, Bell, Settings, Menu, X } from 'lucide-react';
import { KLogoMark } from './KLogoMark';
import { playClickSound } from '../utils/sound';

interface NavItem {
  id: string;
  label: string;
  href: string;
  icon: React.ElementType;
}

const navItems: NavItem[] = [
  { id: 'home', label: 'Home', href: '#home', icon: Home },
  { id: 'projects', label: 'Projects', href: '#projects', icon: FolderKanban },
  { id: 'notification', label: 'Notification', href: '#notification', icon: Bell },
  { id: 'settings', label: 'Settings', href: '#settings', icon: Settings },
];

interface NavbarProps {
  activeTab?: string;
  setActiveTab?: (tab: string) => void;
}

export const Navbar: React.FC<NavbarProps> = ({
  activeTab: externalActiveTab,
  setActiveTab: externalSetActiveTab,
}) => {
  const [internalActiveTab, setInternalActiveTab] = useState<string>('home');
  const [mobileMenuOpen, setMobileMenuOpen] = useState<boolean>(false);

  const activeTab = externalActiveTab !== undefined ? externalActiveTab : internalActiveTab;

  const handleNavClick = (id: string) => {
    playClickSound(); // Tactile click sound for navbar
    if (externalSetActiveTab) {
      externalSetActiveTab(id);
    } else {
      setInternalActiveTab(id);
    }
  };

  return (
    <header className="navbar-header">
      <div className="navbar-top-row">
        {/* Left Section: Logo + Glass Nav */}
        <div className="navbar-left-section">
          {/* Logo & Brand */}
          <div className="logo-brand-container" onClick={() => playClickSound()}>
            <div className="logo-icon-wrapper">
              <KLogoMark size={32} className="logo-icon-img" />
              <div className="logo-glow-behind"></div>
            </div>
            <div className="brand-text-wrapper">
              <span className="brand-name">kravinn</span>
            </div>
          </div>

          {/* Glassmorphism Navigation Bar */}
          <nav className="glass-nav-container desktop-nav">
            <div className="glass-nav-inner">
              {navItems.map((item) => (
                <a
                  key={item.id}
                  href={item.href}
                  className={`glass-nav-item ${activeTab === item.id ? 'active' : ''}`}
                  onClick={(e) => {
                    e.preventDefault();
                    handleNavClick(item.id);
                  }}
                >
                  {item.label}
                </a>
              ))}
            </div>
          </nav>
        </div>

        {/* Right Section: Mobile Hamburger Trigger */}
        <div className="navbar-right-actions">
          <button
            className="mobile-hamburger-btn"
            onClick={() => {
              playClickSound();
              setMobileMenuOpen(!mobileMenuOpen);
            }}
            aria-label="Toggle navigation menu"
          >
            {mobileMenuOpen ? <X size={20} /> : <Menu size={20} />}
          </button>
        </div>
      </div>

      {/* Mobile Glass Dropdown Menu */}
      {mobileMenuOpen && (
        <div className="mobile-glass-dropdown">
          <nav className="mobile-nav-list">
            {navItems.map((item) => {
              const Icon = item.icon;
              return (
                <a
                  key={item.id}
                  href={item.href}
                  className={`mobile-nav-item ${activeTab === item.id ? 'active' : ''}`}
                  onClick={(e) => {
                    e.preventDefault();
                    handleNavClick(item.id);
                    setMobileMenuOpen(false);
                  }}
                >
                  <div className="mobile-item-left">
                    <Icon size={18} className="mobile-nav-icon" />
                    <span>{item.label}</span>
                  </div>
                  {activeTab === item.id && (
                    <span className="mobile-active-dot"></span>
                  )}
                </a>
              );
            })}
          </nav>
        </div>
      )}
    </header>
  );
};
