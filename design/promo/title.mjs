// 把标题层渲染成 3840×2160 的透明 PNG。
//   node title.mjs <标题> <副标题> <输出.png>
// Playwright 和浏览器的路径与 marketing/appstore/tools/build.mjs 一样，用 PLAYWRIGHT_DIR、BROWSER 改。
import { createRequire } from 'node:module'
import path from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const here = path.dirname(fileURLToPath(import.meta.url))
const require = createRequire(process.env.PLAYWRIGHT_DIR ?? path.join(process.env.HOME, '.npm/_npx/9833c18b2d85bc59/node_modules/'))
const { chromium } = require('playwright')
const [title, subtitle, out] = process.argv.slice(2)

const browser = await chromium.launch({
  executablePath: process.env.BROWSER ?? '/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge',
})
const page = await browser.newPage({ viewport: { width: 2560, height: 1440 }, deviceScaleFactor: 1.5 })
await page.goto(pathToFileURL(path.join(here, 'title.html')).href)
await page.evaluate(([title, subtitle]) => {
  document.getElementById('title').textContent = title
  document.getElementById('subtitle').textContent = subtitle
  return document.fonts.ready
}, [title, subtitle])
await page.screenshot({ path: out, omitBackground: true })
await browser.close()
