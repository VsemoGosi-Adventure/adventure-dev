SELECT 'CREATE DATABASE adventure_notifications'
WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = 'adventure_notifications')
\gexec
