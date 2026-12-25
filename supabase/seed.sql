insert into rewards(reward_type, threshold, active)
select 'free_haircut', 5, true
where not exists (select 1 from rewards);
