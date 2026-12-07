-- Phase 3 one-shot legacy retirement: drops retired `auth_tokens` and purges
-- legacy static `admin_pin` settings/users once per database rather than on every replica boot.

DROP TABLE IF EXISTS auth_tokens;
DELETE FROM settings WHERE key = 'admin_pin';
DELETE FROM users WHERE google_sub = 'admin_pin';
