-- 25) 알림 자동 발송 (Supabase 무료 기능 pg_cron·pg_net) --------------------------
-- · 1분마다: 보낼 알림이 쌓여 있을 때만 서버 함수 "push"를 불러 보냄 (없으면 아무것도 안 함)
-- · 매일 21시(한국, = 12시 UTC): "오늘 끊겨요" 저녁 경고를 큐에 넣고, 일주일 지난 보낸 기록은 정리
create extension if not exists pg_cron;
create extension if not exists pg_net;

select cron.schedule('matttam-push-flush', '* * * * *', $job$
  select net.http_post(
    url := 'https://adtuxsxkkpvrbgjlpssb.supabase.co/functions/v1/push',
    body := '{}'::jsonb,
    headers := '{"Content-Type": "application/json"}'::jsonb)
  where exists (select 1 from public.push_queue where sent_at is null);
$job$);

select cron.schedule('matttam-evening', '0 12 * * *', $job$
  select public.push_daily_reminders();
  delete from public.push_queue where sent_at < now() - interval '7 days';
$job$);
