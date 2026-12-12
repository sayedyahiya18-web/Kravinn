const fs = require('fs');
const path = require('path');

const src = `C:\\Users\\user\\.gemini\\antigravity\\brain\\a32d0bbb-2d35-4529-9151-5a5d97586f2e\\media__1786684066362.png`;
const destDir = path.join(__dirname, 'src', 'assets');
const dest = path.join(destDir, 'kravinn-logo.png');

if (!fs.existsSync(destDir)) {
  fs.mkdirSync(destDir, { recursive: true });
}

fs.copyFileSync(src, dest);
console.log('Logo copied successfully to:', dest);
