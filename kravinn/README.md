# Kravinn System Architecture

Kravinn is structured into three clean, isolated projects to ensure flawless local development, builds, and cloud deployments.

```text
kravinn/
├── frontend/     # React + TypeScript + Vite Web Application
├── backend/      # Node.js + Express + WebSocket Server
└── mobile/       # Flutter Cross-Platform Mobile & Desktop Application
```

---

## 🚀 Getting Started

### 1. Frontend Web App (`frontend/`)
React 19, Vite, Framer Motion, and Tailwind/Glassmorphic design system.

```bash
cd frontend
npm install
npm run dev
```

### 2. Backend Server (`backend/`)
Node.js, Express REST endpoints, and real-time WebSocket server.

```bash
cd backend
npm install
npm run dev
```

### 3. Mobile & Desktop App (`mobile/`)
Flutter cross-platform client for Android, iOS, Windows, macOS, Linux, and Web.

```bash
cd mobile
flutter pub get
flutter run
```

---

## ☁️ Deployment Guide

- **Frontend (`frontend/`)**: Ready to deploy directly to **Vercel**, **Netlify**, or **Cloudflare Pages** (Build command: `npm run build`, Output directory: `dist`).
- **Backend (`backend/`)**: Ready to deploy to **Render**, **Railway**, **Fly.io**, or **AWS** (Start command: `npm run start`).
- **Mobile (`mobile/`)**: Build binaries using standard Flutter build tools (`flutter build apk`, `flutter build appbundle`, `flutter build ipa`).
