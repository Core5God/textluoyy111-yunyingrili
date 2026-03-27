#!/usr/bin/env node
/**
 * 飞书运营日历文档 → ops-events.json 同步脚本
 * 
 * 用法：node sync-feishu-events.js [飞书缓存md文件路径]
 * 默认：node sync-feishu-events.js .kiro/feishu-cache/feishu-1eda9b3f77.md
 * 
 * 解析飞书文档中的 Markdown 表格，提取运营事件数据，
 * 输出为 ops-events.json 供 ops-portal.html 动态加载。
 */
const fs = require('fs');
const path = require('path');

const inputFile = process.argv[2] || path.join(__dirname, '.kiro/feishu-cache/feishu-1eda9b3f77.md');
const outputFile = path.join(__dirname, 'ops-events.json');

const md = fs.readFileSync(inputFile, 'utf-8');
const lines = md.split('\n');
const events = [];

for (const line of lines) {
  if (!line.startsWith('|') || line.includes('---') || line.includes('文本')) continue;
  const cols = line.split('|').map(c => c.trim()).filter(Boolean);
  if (cols.length < 4) continue;
  const date = cols[1], name = cols[2], type = cols[3];
  if (!/^\d{4}-\d{2}-\d{2}$/.test(date)) continue;
  events.push({ date, name, type });
}

events.sort((a, b) => a.date.localeCompare(b.date));
fs.writeFileSync(outputFile, JSON.stringify(events, null, 2) + '\n', 'utf-8');
console.log('已同步 ' + events.length + ' 条运营事件 → ' + outputFile);
