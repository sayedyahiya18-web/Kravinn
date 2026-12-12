import React from 'react';

interface KLogoMarkProps {
  size?: number;
  className?: string;
}

export const KLogoMark: React.FC<KLogoMarkProps> = ({ size = 36, className = '' }) => {
  return (
    <svg
      width={size}
      height={size}
      viewBox="0 0 100 100"
      fill="none"
      xmlns="http://www.w3.org/2000/svg"
      className={className}
    >
      <defs>
        {/* Silver Metallic Gradient for Left Stem */}
        <linearGradient id="stemGradient" x1="0%" y1="0%" x2="100%" y2="100%">
          <stop offset="0%" stopColor="#E2E8F0" />
          <stop offset="35%" stopColor="#CBD5E1" />
          <stop offset="70%" stopColor="#94A3B8" />
          <stop offset="100%" stopColor="#64748B" />
        </linearGradient>

        {/* Metallic Gradient for Top Right Arm */}
        <linearGradient id="armGradient" x1="0%" y1="0%" x2="100%" y2="100%">
          <stop offset="0%" stopColor="#F8FAFC" />
          <stop offset="40%" stopColor="#94A3B8" />
          <stop offset="100%" stopColor="#475569" />
        </linearGradient>

        {/* Metallic Gradient for Bottom Right Leg */}
        <linearGradient id="legGradient" x1="0%" y1="0%" x2="100%" y2="100%">
          <stop offset="0%" stopColor="#CBD5E1" />
          <stop offset="50%" stopColor="#94A3B8" />
          <stop offset="100%" stopColor="#334155" />
        </linearGradient>
      </defs>

      {/* Left Vertical Pillar with Rounded Top and Angled Bottom */}
      <path
        d="M 18 20 C 18 10, 36 10, 36 20 L 36 68 L 18 82 Z"
        fill="url(#stemGradient)"
        stroke="#0c0d12"
        strokeWidth="3.5"
        strokeLinejoin="round"
        strokeLinecap="round"
      />

      {/* Top Right Arm */}
      <path
        d="M 40 46 L 75 14 C 79 10, 88 10, 92 14 C 95 17, 95 24, 91 28 L 46 64 Z"
        fill="url(#armGradient)"
        stroke="#0c0d12"
        strokeWidth="3.5"
        strokeLinejoin="round"
        strokeLinecap="round"
      />

      {/* Bottom Right Leg */}
      <path
        d="M 41 55 L 75 90 C 79 94, 88 94, 92 90 C 94 88, 94 81, 90 77 L 53 47 Z"
        fill="url(#legGradient)"
        stroke="#0c0d12"
        strokeWidth="3.5"
        strokeLinejoin="round"
        strokeLinecap="round"
      />
    </svg>
  );
};
