import React, { useState } from 'react';
import { Plus, X, CheckCircle2, Trash2, Calendar, Search, ArrowLeft, QrCode, Key, Wifi, ChevronRight } from 'lucide-react';
import type { Project } from '../types/project';
import { playClickSound, playSlimeSound } from '../utils/sound';

interface ProjectsSectionProps {
  projects: Project[];
  onCreateProject: (project: Project) => void;
  onDeleteProject: (id: string) => void;
}

export const ProjectsSection: React.FC<ProjectsSectionProps> = ({
  projects,
  onCreateProject,
  onDeleteProject,
}) => {
  const [searchQuery, setSearchQuery] = useState<string>('');
  const [isModalOpen, setIsModalOpen] = useState<boolean>(false);
  const [projectName, setProjectName] = useState<string>('');
  const [projectDescription, setProjectDescription] = useState<string>('');
  const [successToast, setSuccessToast] = useState<string | null>(null);
  const [selectedProject, setSelectedProject] = useState<Project | null>(null);

  const filteredProjects = projects.filter(
    (p) =>
      p.name.toLowerCase().includes(searchQuery.toLowerCase()) ||
      p.description.toLowerCase().includes(searchQuery.toLowerCase())
  );

  const handleOpenModal = () => {
    playSlimeSound();
    setIsModalOpen(true);
  };

  const handleCloseModal = () => {
    playSlimeSound();
    setIsModalOpen(false);
  };

  const handleCreateProject = (e: React.FormEvent) => {
    e.preventDefault();
    if (!projectName.trim()) return;

    playSlimeSound();

    const createdName = projectName.trim();
    const newProject: Project = {
      id: Date.now().toString(),
      name: createdName,
      description: projectDescription.trim() || 'No description provided.',
      createdAt: new Date().toLocaleDateString('en-US', {
        month: 'short',
        day: 'numeric',
        year: 'numeric',
      }),
    };

    onCreateProject(newProject);

    setProjectName('');
    setProjectDescription('');
    setIsModalOpen(false);
    setSelectedProject(newProject);

    setSuccessToast(`Project "${createdName}" successfully created!`);
    setTimeout(() => setSuccessToast(null), 3000);
  };

  const handleDelete = (id: string, e: React.MouseEvent) => {
    e.stopPropagation();
    playClickSound();
    if (selectedProject?.id === id) {
      setSelectedProject(null);
    }
    onDeleteProject(id);
  };

  const [pairingMode, setPairingMode] = useState<'select' | 'qr' | 'code'>('select');
  const [pairingCode, setPairingCode] = useState<string[]>(['', '', '', '', '', '']);
  const [cameraActive, setCameraActive] = useState<boolean>(false);
  const videoRef = React.useRef<HTMLVideoElement | null>(null);
  const codeInputRefs = React.useRef<(HTMLInputElement | null)[]>([]);

  // Camera stream handler & live QR scanner detector loop
  React.useEffect(() => {
    let stream: MediaStream | null = null;
    let animId: number | null = null;

    if (selectedProject && pairingMode === 'qr') {
      if (navigator.mediaDevices && navigator.mediaDevices.getUserMedia) {
        navigator.mediaDevices.getUserMedia({ video: { facingMode: 'environment' } })
          .then((s) => {
            stream = s;
            if (videoRef.current) {
              videoRef.current.srcObject = s;
              videoRef.current.play().catch(() => {});
            }
            setCameraActive(true);

            // Native Browser Barcode / QR Detector API loop
            if ('BarcodeDetector' in window) {
              const detector = new (window as any).BarcodeDetector({ formats: ['qr_code', 'code_128', 'ean_13'] });
              const scanLoop = async () => {
                if (videoRef.current && videoRef.current.readyState === videoRef.current.HAVE_ENOUGH_DATA) {
                  try {
                    const barcodes = await detector.detect(videoRef.current);
                    if (barcodes && barcodes.length > 0) {
                      const detectedValue = barcodes[0].rawValue;
                      playClickSound();
                      setSuccessToast(`Paired via QR Code: ${detectedValue}`);
                      setTimeout(() => setSuccessToast(null), 3000);
                      setPairingMode('select');
                      return;
                    }
                  } catch (e) {
                    // Ignore transient frame detection error
                  }
                }
                animId = requestAnimationFrame(scanLoop);
              };
              animId = requestAnimationFrame(scanLoop);
            }
          })
          .catch((err) => {
            console.log('Camera access error or unavailable:', err);
            setCameraActive(false);
          });
      }
    } else {
      setCameraActive(false);
    }

    return () => {
      if (animId) cancelAnimationFrame(animId);
      if (stream) {
        stream.getTracks().forEach((track) => track.stop());
      }
    };
  }, [selectedProject, pairingMode]);

  const handlePairingCodeChange = (index: number, value: string) => {
    if (value.length > 1) {
      // Handle paste
      const digits = value.replace(/\D/g, '').slice(0, 6).split('');
      const newCode = [...pairingCode];
      digits.forEach((d, idx) => {
        if (idx < 6) newCode[idx] = d;
      });
      setPairingCode(newCode);
      const nextIdx = Math.min(digits.length, 5);
      codeInputRefs.current[nextIdx]?.focus();
      return;
    }

    const char = value.slice(-1);
    const newCode = [...pairingCode];
    newCode[index] = char;
    setPairingCode(newCode);

    if (char && index < 5) {
      codeInputRefs.current[index + 1]?.focus();
    }
  };

  const handlePairingCodeKeyDown = (index: number, e: React.KeyboardEvent<HTMLInputElement>) => {
    if (e.key === 'Backspace' && !pairingCode[index] && index > 0) {
      codeInputRefs.current[index - 1]?.focus();
    }
  };

  const handleSelectProject = (project: Project) => {
    playSlimeSound();
    setSelectedProject(project);
    setPairingMode('select');
    setPairingCode(['', '', '', '', '', '']);
  };

  const handleBackToProjects = () => {
    playClickSound();
    setSelectedProject(null);
    setPairingMode('select');
  };

  if (selectedProject) {
    const projectIndex = projects.findIndex((p) => p.id === selectedProject.id);
    const projectNumber = projectIndex !== -1 ? projects.length - projectIndex : 1;

    return (
      <section className="projects-section-container">
        <div className="project-detail-wrapper">
          {/* Top Back Button */}
          <button className="back-projects-btn" onClick={handleBackToProjects}>
            <ArrowLeft size={14} />
            <span>Back to Projects</span>
          </button>

          {/* Project Title Header Card */}
          <div className="project-detail-header-card compact">
            <span className="project-number-tag">#Project {projectNumber}</span>
            <h2 className="project-detail-title-compact">{selectedProject.name}</h2>
          </div>

          {/* Main CONNECT DEVICE Card */}
          <div className="connect-device-main-card">
            {pairingMode === 'select' ? (
              <>
                <div className="connect-device-header">
                  <span className="connect-device-label">CONNECT DEVICE</span>
                  <p className="connect-device-subtitle">
                    Pair a device with <strong>{selectedProject.name}</strong> to open the terminal bridge.
                  </p>
                </div>

                {/* Options List Container */}
                <div className="pairing-options-box">
                  {/* Option 1: Scan QR Code */}
                  <div
                    className="pairing-option-row"
                    onClick={() => {
                      playSlimeSound();
                      setPairingMode('qr');
                    }}
                  >
                    <div className="option-icon-box">
                      <QrCode size={20} className="option-icon" />
                    </div>
                    <div className="option-text-col">
                      <h4 className="option-title">Scan QR code</h4>
                      <p className="option-desc">Point your device camera at the code</p>
                    </div>
                    <ChevronRight size={18} className="option-chevron" />
                  </div>

                  <div className="pairing-options-divider" />

                  {/* Option 2: Enter Pairing Code */}
                  <div
                    className="pairing-option-row"
                    onClick={() => {
                      playSlimeSound();
                      setPairingMode('code');
                    }}
                  >
                    <div className="option-icon-box">
                      <Key size={20} className="option-icon" />
                    </div>
                    <div className="option-text-col">
                      <h4 className="option-title">Enter pairing code</h4>
                      <p className="option-desc">Type the 6-digit code from your terminal</p>
                    </div>
                    <ChevronRight size={18} className="option-chevron" />
                  </div>
                </div>

                {/* Wi-Fi Info Banner */}
                <div className="wifi-info-banner">
                  <Wifi size={18} className="wifi-icon" />
                  <p className="wifi-banner-text">
                    Connect this phone to the same Wi-Fi as your computer. Pairing does not work over mobile data.
                  </p>
                </div>
              </>
            ) : pairingMode === 'qr' ? (
              <>
                <button className="pairing-back-btn" onClick={() => setPairingMode('select')}>
                  <ArrowLeft size={14} />
                  <span>Pairing options</span>
                </button>

                <div className="qr-scanner-wrapper">
                  <div className="qr-scanner-frame">
                    <video ref={videoRef} className="qr-camera-video" playsInline muted autoPlay />
                    {!cameraActive && (
                      <div className="qr-camera-placeholder">
                        <div className="simulated-camera-pattern" />
                      </div>
                    )}
                    {/* Scanner Frame Overlay Corners */}
                    <div className="scanner-corner corner-top-left" />
                    <div className="scanner-corner corner-top-right" />
                    <div className="scanner-corner corner-bottom-left" />
                    <div className="scanner-corner corner-bottom-right" />
                  </div>
                  <p className="qr-scanner-hint">Hold the QR code steady inside the frame</p>
                </div>

                {/* Wi-Fi Info Banner */}
                <div className="wifi-info-banner">
                  <Wifi size={18} className="wifi-icon" />
                  <p className="wifi-banner-text">
                    Connect this phone to the same Wi-Fi as your computer. Pairing does not work over mobile data.
                  </p>
                </div>
              </>
            ) : (
              <>
                <button className="pairing-back-btn" onClick={() => setPairingMode('select')}>
                  <ArrowLeft size={14} />
                  <span>Pairing options</span>
                </button>

                <div className="pairing-code-wrapper">
                  <span className="connect-device-label">PAIRING CODE</span>
                  <p className="connect-device-subtitle">
                    Enter the 6-digit code shown in your terminal bridge.
                  </p>

                  {/* 6 Digit Inputs */}
                  <div className="digit-inputs-grid">
                    {pairingCode.map((digit, index) => (
                      <input
                        key={index}
                        ref={(el) => {
                          codeInputRefs.current[index] = el;
                        }}
                        type="text"
                        inputMode="numeric"
                        maxLength={1}
                        value={digit}
                        onChange={(e) => handlePairingCodeChange(index, e.target.value)}
                        onKeyDown={(e) => handlePairingCodeKeyDown(index, e.key)}
                        className="digit-input-box"
                      />
                    ))}
                  </div>

                  {/* Verify & Connect Button */}
                  <button
                    className="verify-connect-btn"
                    onClick={() => {
                      playClickSound();
                      setSuccessToast('Device paired successfully!');
                      setTimeout(() => setSuccessToast(null), 3000);
                      setPairingMode('select');
                    }}
                  >
                    <span>Verify & connect</span>
                  </button>
                </div>
              </>
            )}
          </div>

          {/* Project Details Card */}
          <div className="project-details-bottom-card">
            <div className="project-details-header-pill">
              <span>Project Details</span>
            </div>
            {pairingMode === 'code' && (
              <div className="project-details-body fade-in margin-top-16">
                <div className="memory-section">
                  <span className="memory-subtitle">DESCRIPTION</span>
                  <p className="memory-text">{selectedProject.description}</p>
                </div>
                <div className="memory-section margin-top-12">
                  <span className="memory-subtitle">CREATED DATE</span>
                  <p className="memory-text">{selectedProject.createdAt}</p>
                </div>
              </div>
            )}
          </div>
        </div>
      </section>
    );
  }

  return (
    <section className="projects-section-container">
      {/* Toast Notification */}
      {successToast && (
        <div className="glass-toast">
          <CheckCircle2 size={16} className="toast-icon" />
          <span>{successToast}</span>
        </div>
      )}

      {/* Top Search Controls */}
      {projects.length > 0 && (
        <div className="projects-top-bar">
          <div className="projects-search-box">
            <Search size={16} className="search-icon" />
            <input
              type="text"
              placeholder="Search projects..."
              value={searchQuery}
              onChange={(e) => setSearchQuery(e.target.value)}
              className="projects-search-input"
            />
          </div>
        </div>
      )}

      {/* Single "+ Create New Project" Option Card */}
      <div className="single-create-container">
        <div
          className="project-tile-card create-tile single-option"
          onClick={handleOpenModal}
        >
          <div className="create-tile-icon-wrapper">
            <Plus size={24} className="create-plus-icon" />
          </div>
          <span className="create-tile-label">Create New Project</span>
        </div>
      </div>

      {/* Projects Grid Below Create Button */}
      {projects.length > 0 && filteredProjects.length === 0 ? (
        <div className="projects-empty-card">
          <h3 className="empty-title">No Matching Projects</h3>
          <p className="empty-description">No projects match "{searchQuery}".</p>
        </div>
      ) : (
        <div className="projects-grid">
          {filteredProjects.map((project, index) => {
            const projectIndex = projects.findIndex((p) => p.id === project.id);
            const projectNumber = projectIndex !== -1 ? projects.length - projectIndex : index + 1;

            return (
              <div
                key={project.id}
                className="project-card clickable-project-card"
                onClick={() => handleSelectProject(project)}
              >
                <div className="project-card-header">
                  <span className="project-number-tag">#Project {projectNumber}</span>
                  <button
                    className="project-delete-btn"
                    onClick={(e) => handleDelete(project.id, e)}
                    title="Delete project"
                    aria-label="Delete project"
                  >
                    <Trash2 size={16} />
                  </button>
                </div>

                <h2 className="project-card-title">{project.name}</h2>
                <p className="project-card-description">{project.description}</p>

                <div className="project-card-footer">
                  <div className="project-date">
                    <Calendar size={14} className="calendar-icon" />
                    <span>{project.createdAt}</span>
                  </div>
                </div>
              </div>
            );
          })}
        </div>
      )}

      {/* High-End Glassmorphism Modal Popup */}
      {isModalOpen && (
        <div className="premium-modal-backdrop" onClick={handleCloseModal}>
          <div
            className="premium-glass-modal"
            onClick={(e) => e.stopPropagation()}
          >
            <div className="modal-top-row">
              <h2 className="modal-heading">Create New Project</h2>
              <button
                type="button"
                className="modal-close-icon-btn"
                onClick={handleCloseModal}
                aria-label="Close modal"
              >
                <X size={18} />
              </button>
            </div>

            <form onSubmit={handleCreateProject} className="modal-popup-form">
              <div className="form-group">
                <label className="form-label">Project Name</label>
                <input
                  type="text"
                  placeholder="Enter project name..."
                  value={projectName}
                  onChange={(e) => setProjectName(e.target.value)}
                  className="glass-input"
                  autoFocus
                  required
                />
              </div>

              <div className="form-group">
                <label className="form-label">Project Description</label>
                <textarea
                  placeholder="Briefly describe your project goals..."
                  value={projectDescription}
                  onChange={(e) => setProjectDescription(e.target.value)}
                  className="glass-textarea"
                  rows={4}
                />
              </div>

              <div className="modal-submit-row">
                <button type="submit" className="premium-submit-btn">
                  <span>Create Project</span>
                </button>
              </div>
            </form>
          </div>
        </div>
      )}
    </section>
  );
};
