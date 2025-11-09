package main

import (
	"context"
	"time"

	tarantool "github.com/tarantool/go-tarantool/v2"
)

type TarantoolConn struct {
	Addr string
	User string
	Pass string
}

type tntStore struct {
	cfg TarantoolConn
	cl  *tarantool.Connection
}

func NewTarantoolStorage(c TarantoolConn) DialogStorage { return &tntStore{cfg: c} }

func (s *tntStore) Init(ctx context.Context) error {
	dialer := tarantool.NetDialer{
		Address:  s.cfg.Addr, // "tarantool:3301"
		User:     s.cfg.User,
		Password: s.cfg.Pass,
	}
	opts := tarantool.Opts{
		Timeout:       5 * time.Second, // таймаут на ответ запроса
		Reconnect:     2 * time.Second, // период попыток переподключения
		MaxReconnects: 5,
	}
	conn, err := tarantool.Connect(ctx, dialer, opts)
	if err != nil {
		return err
	}
	s.cl = conn
	return nil
}

func (s *tntStore) Close() error {
	if s.cl != nil {
		s.cl.Close()
	}
	return nil
}

func (s *tntStore) Send(_ context.Context, from, to, text string, ts time.Time) error {
	args := []interface{}{from, to, text, ts.UTC().Format(time.RFC3339Nano)}
	_, err := s.cl.Do(
		tarantool.NewCallRequest("udf_send_message").Args(args),
	).Get()
	return err
}

func (s *tntStore) List(_ context.Context, a, b string, limit, offset int) ([]*DialogMessage, error) {
	args := []interface{}{a, b, limit, offset}
	raw, err := s.cl.Do(
		tarantool.NewCallRequest("udf_get_dialog").Args(args),
	).Get()
	if err != nil {
		return nil, err
	}
	out := make([]*DialogMessage, 0, len(raw))
	for _, row := range raw {
		// ожидаем кортеж вида: {from, to, text, ts_iso}
		tup, ok := row.([]interface{})
		if !ok || len(tup) < 4 {
			continue
		}
		from, _ := tup[0].(string)
		to, _ := tup[1].(string)
		text, _ := tup[2].(string)
		iso, _ := tup[3].(string)
		tm, _ := time.Parse(time.RFC3339Nano, iso)

		out = append(out, &DialogMessage{
			From:      from,
			To:        to,
			Text:      text,
			Timestamp: tm,
		})
	}
	return out, nil
}

func (s *tntStore) DialogsForUser(_ context.Context, user string, limit, offset int) ([]*DialogPreview, error) {
	args := []interface{}{user, limit, offset}
	raw, err := s.cl.Do(
		tarantool.NewCallRequest("udf_list_user_dialogs").Args(args),
	).Get()
	if err != nil {
		return nil, err
	}
	out := make([]*DialogPreview, 0, len(raw))
	for _, row := range raw {
		// ожидаем: {peer, last_text, ts_iso}
		tup, ok := row.([]interface{})
		if !ok || len(tup) < 3 {
			continue
		}
		peer, _ := tup[0].(string)
		lastText, _ := tup[1].(string)
		iso, _ := tup[2].(string)
		tm, _ := time.Parse(time.RFC3339Nano, iso)

		out = append(out, &DialogPreview{
			Peer:          peer,
			LastText:      lastText,
			LastTimestamp: tm,
		})
	}
	return out, nil
}
