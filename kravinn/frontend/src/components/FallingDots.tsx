import React, { useEffect, useRef } from 'react';

interface Particle {
  x: number;
  y: number;
  radius: number;
  opacity: number;
  speedY: number;
  speedX: number;
  twinkleSpeed: number;
  twinkleDirection: number;
}

export const FallingDots: React.FC = () => {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;

    const ctx = canvas.getContext('2d');
    if (!ctx) return;

    let animationFrameId: number;
    let particles: Particle[] = [];

    const handleResize = () => {
      const dpr = window.devicePixelRatio || 1;
      canvas.width = window.innerWidth * dpr;
      canvas.height = window.innerHeight * dpr;
      canvas.style.width = `${window.innerWidth}px`;
      canvas.style.height = `${window.innerHeight}px`;
      ctx.scale(dpr, dpr);
      initParticles();
    };

    const initParticles = () => {
      particles = [];
      const screenArea = window.innerWidth * window.innerHeight;
      // Slightly sparser particle count so screen stays dark and clean
      const count = Math.min(Math.floor(screenArea / 10000), 90);

      for (let i = 0; i < count; i++) {
        particles.push({
          x: Math.random() * window.innerWidth,
          y: Math.random() * window.innerHeight,
          radius: Math.random() * 1.0 + 0.4, // tiny crisp dots: 0.4px to 1.4px
          opacity: Math.random() * 0.18 + 0.05, // very subtle low opacity (0.05 - 0.23)
          speedY: Math.random() * 0.5 + 0.15, // ultra-gentle fall speed
          speedX: (Math.random() - 0.5) * 0.2, // light subtle drift
          twinkleSpeed: Math.random() * 0.008 + 0.002,
          twinkleDirection: Math.random() > 0.5 ? 1 : -1,
        });
      }
    };

    handleResize();
    window.addEventListener('resize', handleResize);

    const animate = () => {
      ctx.clearRect(0, 0, window.innerWidth, window.innerHeight);

      for (let i = 0; i < particles.length; i++) {
        const p = particles[i];

        // Soft subtle twinkling without brightening background
        p.opacity += p.twinkleSpeed * p.twinkleDirection;
        if (p.opacity >= 0.22) {
          p.opacity = 0.22;
          p.twinkleDirection = -1;
        } else if (p.opacity <= 0.04) {
          p.opacity = 0.04;
          p.twinkleDirection = 1;
        }

        // Movement
        p.y += p.speedY;
        p.x += p.speedX;

        // Wrap edges
        if (p.y > window.innerHeight + 5) {
          p.y = -5;
          p.x = Math.random() * window.innerWidth;
        }
        if (p.x > window.innerWidth + 5) {
          p.x = -5;
        } else if (p.x < -5) {
          p.x = window.innerWidth + 5;
        }

        // Draw crisp tiny dot with faint opacity
        ctx.beginPath();
        ctx.arc(p.x, p.y, p.radius, 0, Math.PI * 2);
        ctx.fillStyle = `rgba(255, 255, 255, ${p.opacity.toFixed(3)})`;
        ctx.fill();
      }

      animationFrameId = requestAnimationFrame(animate);
    };

    animate();

    return () => {
      window.removeEventListener('resize', handleResize);
      cancelAnimationFrame(animationFrameId);
    };
  }, []);

  return (
    <canvas
      ref={canvasRef}
      style={{
        position: 'fixed',
        top: 0,
        left: 0,
        width: '100vw',
        height: '100vh',
        pointerEvents: 'none',
        zIndex: 0,
      }}
    />
  );
};
