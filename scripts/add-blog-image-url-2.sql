-- Adds an optional second (mid-article) image to blog posts. Safe to re-run.
-- Run once in the Supabase SQL Editor. The public site (src/data/blog.ts)
-- and this panel's Blog form both tolerate the column being absent until then.
alter table blog_posts add column if not exists image_url_2 text;
