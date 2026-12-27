# Plan 003: BYOK AI, On-Device Foundation Models & Generic Vault

## Goal
Ship App Store-compliant AI meeting prep and Markdown vault workflows with **zero personal provider proxies** and **zero hardcoded domain templates**.

## Compliance guardrails
- **Do NOT** bundle or wrap personal Claude/ChatGPT consumer subscriptions (violates provider ToS & App Review).
- **Do NOT** request Google `gmail.modify` (triggers annual third-party CASA security audit).

## Steps
1. **BYOK AI Provider Client (`LumettoCore`)**:
   - Support **OpenAI**, **Anthropic Messages API**, **Ollama / Local OpenAI-compatible**, and **Custom Base URL** (API key stored in Apple Keychain).
   - Support **Apple Foundation Models** (on-device, OS-gated) as a zero-key default for summarizing meeting context into prep notes.
2. **Generic Markdown / Obsidian Vault**:
   - Full-body search across the user's bookmarked folder, excluding hidden dot-folders and user-configured excluded folder names (default: `node_modules`, `templates`, `private`, `backups`).
   - Non-destructive prep-note creation strictly using `O_CREAT | O_EXCL` into a configurable subfolder (default: `Meeting Notes/`).
   - Optional generic **People notes** and **Meeting templates** folder pickers (replaces hardcoded personal rosters/templates).
3. **Generic Decision Deck (optional)**:
   - Allow users to point the Tinder-style card deck at any Markdown table (`| # | Topic | Option A | Option B | Owner |`) inside their vault and pick an append-only log file.

## Done criteria
- Zero hardcoded personal paths, emails, or domain-specific names.
- Works offline with Apple on-device summaries or local Ollama.
