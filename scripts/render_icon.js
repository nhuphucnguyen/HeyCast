// Re-renders assets/AppIcon.iconset from the SVG masters in assets/icon/.
// Only needed after editing the SVGs; make_app.sh uses the committed PNGs.
// Usage: node scripts/render_icon.js   (needs Playwright with Chromium)
const { chromium } = require('playwright');
const fs = require('fs');
const path = require('path');

const root = path.join(__dirname, '..');
const svg = name => 'data:image/svg+xml;base64,' +
    fs.readFileSync(path.join(root, 'assets/icon', name)).toString('base64');
const out = path.join(root, 'assets/AppIcon.iconset');

// 16 and 32 px use a simplified master (thicker trail, no glow) so they stay legible.
const sizes = [
    ['16x16', 16, true], ['16x16@2x', 32, true], ['32x32', 32, true], ['32x32@2x', 64, false],
    ['128x128', 128, false], ['128x128@2x', 256, false], ['256x256', 256, false],
    ['256x256@2x', 512, false], ['512x512', 512, false], ['512x512@2x', 1024, false],
];

(async () => {
    fs.mkdirSync(out, { recursive: true });
    const browser = await chromium.launch();
    const page = await browser.newPage({ deviceScaleFactor: 1 });
    for (const [name, px, small] of sizes) {
        const src = svg(small ? 'heycast-icon-small.svg' : 'heycast-icon.svg');
        await page.setViewportSize({ width: px, height: px });
        await page.setContent(`<body style="margin:0"><img src="${src}" width="${px}" height="${px}" style="display:block"></body>`);
        await page.screenshot({ path: path.join(out, `icon_${name}.png`), omitBackground: true });
    }
    await browser.close();
    console.log(`iconset written to ${out}`);
})();
