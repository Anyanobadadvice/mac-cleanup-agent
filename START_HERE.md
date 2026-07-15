# Mac Cleanup Agent — установка

Локальный еженедельный помощник для macOS. Docker, Homebrew, Python, Node.js и `sudo` не нужны.

1. Распакуйте архив.
2. Передайте выбранному агенту (Codex, Claude Code или Gemini) этот prompt:

```text
Установи Mac Cleanup Agent из этой папки. Сначала прочитай README.md,
agent/operating-rules.md, agent/safety-policy.md и platform/<platform>/SKILL.md.
Покажи мне план и значения weekday/hour/minute/trash-days. Не используй sudo,
неограниченные режимы или широкие команды Docker. Выполни install.sh только
после моего подтверждения; затем запусти scripts/validate-install.sh.
```

Замените `<platform>` на `codex`, `claude` или `gemini`. При установке выберите корзину: 7, 14 (рекомендуется) или `never`.

`launchd` запускает read-only сканирование раз в неделю. Автоматически обрабатывается только корзина по выбранному сроку; остальные кандидаты требуют подтверждения. История и отчёты находятся в `~/Library/Application Support/NoBadAdvice/MacCleanupAgent/`.
