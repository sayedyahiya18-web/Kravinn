import React from 'react';
import type { Project } from '../types/project';

interface NotificationSectionProps {
  selectedProject?: Project | null;
}

export const NotificationSection: React.FC<NotificationSectionProps> = () => {
  return (
    <section className="notifications-section-container">
      <div className="notifications-header-bar">
        <h2 className="notifications-title">Notifications</h2>
      </div>
      <div className="notifications-blank-canvas" style={{ minHeight: '300px' }}>
        {/* Blank view for future notifications customization */}
      </div>
    </section>
  );
};
