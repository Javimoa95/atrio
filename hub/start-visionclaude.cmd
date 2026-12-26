@echo off
title VisionClaude (Claude Code)
cd /d "%USERPROFILE%\Documents\Codex\VisionClaude"
rem Claude Code asks to confirm the development channel at every start: press Enter, then minimise this window.
claude --dangerously-load-development-channels "server:visionclaude"
