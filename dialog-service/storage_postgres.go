package main

import (
	"context"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

type pgStore struct {
	dsn string
	db  *pgxpool.Pool
}

func NewPostgresStorage(dsn string) DialogStorage { return &pgStore{dsn: dsn} }

func (s *pgStore) Init(ctx context.Context) error {
	db, err := pgxpool.New(ctx, s.dsn)
	if err != nil {
		return err
	}
	s.db = db
	// схема
	_, err = s.db.Exec(ctx, `
CREATE TABLE IF NOT EXISTS dialog_messages (
  id BIGSERIAL PRIMARY KEY,
  dialog_key TEXT NOT NULL,
  from_user TEXT NOT NULL,
  to_user   TEXT NOT NULL,
  text      TEXT NOT NULL,
  ts        TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_dialog_messages_key_ts ON dialog_messages(dialog_key, ts);
`)
	return err
}

func (s *pgStore) Close() error {
	if s.db != nil {
		s.db.Close()
	}
	return nil
}

func (s *pgStore) Send(ctx context.Context, from, to, text string, ts time.Time) error {
	k := key(from, to)
	_, err := s.db.Exec(ctx, `INSERT INTO dialog_messages (dialog_key, from_user, to_user, text, ts) VALUES ($1,$2,$3,$4,$5)`,
		k, from, to, text, ts.UTC())
	return err
}

func (s *pgStore) List(ctx context.Context, a, b string, limit, offset int) ([]*DialogMessage, error) {
	k := key(a, b)
	rows, err := s.db.Query(ctx, `
SELECT from_user, to_user, text, ts
FROM dialog_messages
WHERE dialog_key=$1
ORDER BY ts ASC
LIMIT $2 OFFSET $3
`, k, limit, offset)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []*DialogMessage
	for rows.Next() {
		var m DialogMessage
		if err := rows.Scan(&m.From, &m.To, &m.Text, &m.Timestamp); err != nil {
			return nil, err
		}
		out = append(out, &m)
	}
	return out, rows.Err()
}

func (s *pgStore) DialogsForUser(ctx context.Context, user string, limit, offset int) ([]*DialogPreview, error) {
	rows, err := s.db.Query(ctx, `
WITH last AS (
  SELECT DISTINCT ON (dialog_key)
         dialog_key, from_user, to_user, text, ts
  FROM dialog_messages
  WHERE from_user = $1 OR to_user = $1
  ORDER BY dialog_key, ts DESC
)
SELECT CASE WHEN from_user = $1 THEN to_user ELSE from_user END AS peer,
       text, ts
FROM last
ORDER BY ts DESC
LIMIT $2 OFFSET $3
`, user, limit, offset)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var out []*DialogPreview
	for rows.Next() {
		var p DialogPreview
		if err := rows.Scan(&p.Peer, &p.LastText, &p.LastTimestamp); err != nil {
			return nil, err
		}
		out = append(out, &p)
	}
	return out, rows.Err()
}
