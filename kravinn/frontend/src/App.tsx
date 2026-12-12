import React, { useState } from 'react';
import { FallingDots } from './components/FallingDots';
import { Navbar } from './components/Navbar';
import { HomeSection } from './components/HomeSection';
import { ProjectsSection } from './components/ProjectsSection';
import { NotificationSection } from './components/NotificationSection';
import { SettingsSection } from './components/SettingsSection';
import type { Project } from './types/project';

export const App: React.FC = () => {
  const [activeTab, setActiveTab] = useState<string>('home');
  const [projects, setProjects] = useState<Project[]>([]);
  const [selectedProject, setSelectedProject] = useState<Project | null>(null);

  const handleCreateProject = (newProject: Project) => {
    setProjects((prev) => [newProject, ...prev]);
    setSelectedProject(newProject);
  };

  const handleDeleteProject = (id: string) => {
    setProjects((prev) => prev.filter((p) => p.id !== id));
    if (selectedProject?.id === id) {
      setSelectedProject(null);
    }
  };

  return (
    <div className="app-main-layout">
      {/* Background Falling Dots Animation */}
      <FallingDots />

      {/* Top Left Blended Logo Header */}
      <Navbar activeTab={activeTab} setActiveTab={setActiveTab} />

      {/* Main Content Area positioned below logo with generous space */}
      <main className="app-content-wrapper">
        {activeTab === 'home' && <HomeSection />}
        {activeTab === 'projects' && (
          <ProjectsSection
            projects={projects}
            onCreateProject={handleCreateProject}
            onDeleteProject={handleDeleteProject}
          />
        )}
        {activeTab === 'notification' && (
          <NotificationSection selectedProject={selectedProject || (projects.length > 0 ? projects[0] : null)} />
        )}
        {activeTab === 'settings' && <SettingsSection />}
      </main>
    </div>
  );
};

export default App;
