# frozen_string_literal: true
# Writes through relations and associations against plain expectations.
require "active_record"; require "set"
A = ENV.fetch("ADAPTER"); SEED = (ENV["SEED"] || rand(10**6)).to_i; R = Random.new(SEED); T0 = Time.now; LIMIT = (ENV["SECS"] || 240).to_i
ActiveRecord::Base.establish_connection(case A
  when "sqlite3" then { adapter: "sqlite3", database: ":memory:" }
  when "postgresql" then { adapter: "postgresql", host: "127.0.0.1", username: "postgres", password: "pw", database: "postgres" }
  else { adapter: A, host: "127.0.0.1", username: "root", password: "pw", database: "fuzz" } end)
ActiveRecord::Schema.verbose = false
ActiveRecord::Schema.define do
  create_table(:authors, force: true) { |t| t.string :name; t.integer :grade; t.integer :mentor_id; t.integer :posts_count, default: 0; t.integer :hits, default: 0; t.integer :lock_version, default: 0; t.datetime :updated_at }
  create_table(:posts, force: true) { |t| t.string :type; t.integer :author_id; t.integer :score; t.integer :hits, default: 0; t.integer :comments_count, default: 0; t.integer :taggings_count, default: 0; t.datetime :updated_at }
  create_table(:comments, force: true) { |t| t.integer :post_id; t.integer :author_id; t.integer :score; t.integer :hits, default: 0; t.datetime :updated_at }
  create_table(:tags, force: true) { |t| t.string :name; t.integer :taggings_count, default: 0 }
  create_table(:taggings, force: true) { |t| t.integer :tag_id; t.integer :post_id; t.integer :score }
  create_table(:seats, primary_key: [:rw, :num], force: true) { |t| t.integer :rw; t.integer :num; t.integer :author_id; t.integer :score; t.integer :hits, default: 0; t.datetime :updated_at }
  create_table(:stocks, force: true) { |t| t.string :sku, null: false; t.integer :shop, null: false; t.integer :qty; t.string :note; t.index [:sku, :shop], unique: true }
end
class ApplicationRecord < ActiveRecord::Base; self.abstract_class = true; end
class Author < ApplicationRecord; belongs_to :mentor, class_name: "Author", optional: true; has_many :pupils, class_name: "Author", foreign_key: :mentor_id; has_many :posts; has_many :comments; has_many :seats; has_many :got, through: :posts, source: :comments; end
class Post < ApplicationRecord; belongs_to :author, optional: true, counter_cache: true; has_many :comments; has_many :taggings; has_many :tags, through: :taggings; end
class Comment < ApplicationRecord; belongs_to :post, optional: true, counter_cache: true; belongs_to :author, optional: true; end
class Tag < ApplicationRecord; has_many :taggings; has_many :posts, through: :taggings; end
class Tagging < ApplicationRecord; belongs_to :tag, optional: true, counter_cache: true; belongs_to :post, optional: true, counter_cache: true; end
class Seat < ApplicationRecord; belongs_to :author, optional: true; end
class Stock < ApplicationRecord; end
ALLM = [Author, Post, Comment, Tag, Tagging, Seat, Stock]
class Array; def rnd = self[R.rand(size)]; end
def fk(n) = R.rand < 0.15 ? nil : 1 + R.rand(n)
def sc = [nil, 0, 1, 2, 3].rnd
def fill
  ALLM.each { |m| m.unscoped.delete_all }
  Author.insert_all((1..6).map { |i| { id: i, name: %w[a b c].rnd, grade: sc, mentor_id: fk(6) } })
  Post.insert_all((1..9).map { |i| { id: i, author_id: fk(6), score: sc } })
  Comment.insert_all((1..14).map { |i| { id: i, post_id: fk(9), author_id: fk(6), score: sc } })
  Tag.insert_all((1..4).map { |i| { id: i, name: "t#{i}" } })
  Tagging.insert_all((1..14).map { |i| { id: i, tag_id: fk(4), post_id: fk(9), score: sc } })
  Seat.insert_all([1, 2, 3].product([1, 2, 3]).map { |r, n| { rw: r, num: n, author_id: fk(6), score: sc } })
  recount
end
def recount
  Author.all.each { |a| a.update_columns(posts_count: Post.where(author_id: a.id).count) }
  Post.all.each { |p| p.update_columns(comments_count: Comment.where(post_id: p.id).count, taggings_count: Tagging.where(post_id: p.id).count) }
  Tag.all.each { |t| t.update_columns(taggings_count: Tagging.where(tag_id: t.id).count) }
end
def dump(m) = m.unscoped.order(m.primary_key).map { |r| r.attributes }
SEEN = Hash.new(0); CNT = Hash.new(0)
def bad(kind, text, want, got, sql = nil)
  k = kind + (got.is_a?(Exception) ? " " + got.class.name + " " + got.message[0, 70] : ""); SEEN[k] += 1
  return if SEEN[k] > 3
  puts "RESULT BAD #{kind} | #{text}\n   want #{want.inspect[0, 400]}\n   got  #{(got.is_a?(Exception) ? got.class.name + ": " + got.message : got.inspect)[0, 400]}\n   sql #{Array(sql).join(" ;; ")[0, 900]}"
end
SQL = []; ActiveSupport::Notifications.subscribe("sql.active_record") { |*, p| SQL << p[:sql] if p[:sql] =~ /\A\s*(UPDATE|DELETE|INSERT)/i }
def tx(kind, text)
  CNT[kind] += 1; res = nil
  ActiveRecord::Base.transaction(requires_new: true) { SQL.clear; res = begin; yield; rescue StandardError => e; e; end; raise ActiveRecord::Rollback }
  res
end
JOINS = { Author => { posts: Post, mentor: Author, comments: Comment, got: Comment, seats: Seat, pupils: Author }, Post => { author: Author, comments: Comment, tags: Tag, taggings: Tagging }, Comment => { post: Post, author: Author }, Seat => { author: Author } }
NUM = { Author => :grade, Post => :score, Comment => :score, Seat => :score, Tagging => :score, Tag => :id }
def relation(m)
  t = +m.name; q = m.all; c = NUM[m]; joined = nil; uniq = true
  if R.rand < 0.6
    j = JOINS[m].keys.rnd; how = %i[joins left_joins].rnd; q = q.public_send(how, j); t << ".#{how}(:#{j})"; jm = JOINS[m][j]; joined = [j, jm]
    if jm != m && R.rand < 0.7 then v = [sc, [0, 1], (1..)].rnd; q = q.where(j => { NUM[jm] => v }); t << ".where(#{j}: {#{NUM[jm]}: #{v.inspect}})"; end
  end
  if R.rand < 0.6 then v = [sc, [0, 1, nil], (1..), (..2)].rnd; q = q.where(c => v); t << ".where(#{c}: #{v.inspect})"; end
  if R.rand < 0.15 then q = q.where.not(c => 1); t << ".where.not(#{c}: 1)"; end
  pk = Array(m.primary_key)
  lim = false
  if R.rand < 0.55
    d = %i[asc desc].rnd; ob = pk.to_h { [_1, d] }
    if R.rand < 0.4 then ob = { c => %i[asc desc].rnd }.merge(ob) end
    q = q.order(ob); t << ".order(#{ob})"
    if R.rand < 0.7 then l = R.rand(5); q = q.limit(l); t << ".limit(#{l})"; lim = true; if R.rand < 0.4 then o = R.rand(4); q = q.offset(o); t << ".offset(#{o})"; end; end
  end
  if R.rand < 0.2 then q = q.distinct; t << ".distinct"; end
  if R.rand < 0.12 && !lim then g = pk.map { "#{m.table_name}.#{_1}" }; q = q.group(*g).having("COUNT(*) > 1"); t << ".group(#{g}).having(COUNT(*) > 1)"; end
  [q, t]
end
def keys(m, recs) = recs.map { |r| Array(m.primary_key).map { |k| r[k] } }
def rel_round
  m = [Author, Post, Comment, Seat].rnd; q, t = relation(m); pk = Array(m.primary_key)
  want = begin; keys(m, q.to_a).uniq.sort; rescue StandardError; return; end
  before = dump(m); kb = ->(rows) { rows.map { |h| h.values_at(*pk) } }
  others = (ALLM - [m]).map { [_1, dump(_1)] }
  op = %i[update_all update_all_sql update_counters touch_all delete_all destroy_all delete_by].rnd
  r = tx(op.to_s, t) do
    n = case op
        when :update_all then q.update_all(hits: 7)
        when :update_all_sql then q.update_all("hits = 7")
        when :update_counters then q.update_counters(hits: 7)
        when :touch_all then q.touch_all(time: Time.utc(2020))
        when :delete_all then q.delete_all
        when :destroy_all then q.destroy_all.size
        when :delete_by then q.delete_by(NUM[m] => 1) end
    [n, dump(m), others.all? { |o, d| dump(o) == d }]
  end
  text = "#{t}.#{op}"
  if r.is_a?(Exception) then bad(op.to_s, text, want, r, SQL.dup); return; end
  n, after, same = r
  changed = case op
            when :touch_all then after.select { _1["updated_at"]&.year == 2020 }
            when :delete_all, :destroy_all then before.reject { |h| kb.(after).include?(h.values_at(*pk)) }
            when :delete_by then before.reject { |h| kb.(after).include?(h.values_at(*pk)) }
            else after.select { _1["hits"] != 0 } end
  if op == :delete_by then want = before.select { |h| want.include?(h.values_at(*pk)) && h[NUM[m].to_s] == 1 }.map { _1.values_at(*pk) } unless t.include?("limit"); return if t.include?("limit"); end
  got = kb.(changed).uniq.sort
  bad(op.to_s, text, want.sort, got, SQL.dup) if got != want.sort
  bad("#{op} result", text, want.size, n, SQL.dup) if got == want.sort && n != want.size
  bad("#{op} multiplied", text, 7, changed.map { _1["hits"] }, SQL.dup) if op == :update_counters && changed.any? { _1["hits"] != 7 }
  bad("#{op} other table", text, true, same) unless same || op == :destroy_all
end
def counters_ok = [Author.all.all? { |a| a.posts_count == Post.where(author_id: a.id).count }, Post.all.all? { |p| p.comments_count == Comment.where(post_id: p.id).count }, Post.all.all? { |p| p.taggings_count == Tagging.where(post_id: p.id).count }, Tag.all.all? { |t| t.taggings_count == Tagging.where(tag_id: t.id).count }]
def assoc_round
  o, a, tm = [[Author, :posts, Post], [Post, :comments, Comment], [Post, :tags, Tag], [Tag, :posts, Post], [Author, :pupils, Author]].rnd
  rec = o.find(o.ids.rnd); cur = rec.public_send(a).ids.sort; pool = tm.ids; pick = pool.sample(R.rand(4), random: R); through = %i[tags posts].include?(a) && o != Author
  pre = [true, false].rnd; op = %i[assign ids append append2 delete destroy clear delete_all destroy_all build_save belongs reparent].rnd; dup = R.rand < 0.2 && pick.any?
  text = "#{o.name}(#{rec.id}).#{a} #{op} #{pick}#{" loaded" if pre}#{" dup" if dup} from #{cur}"
  r = tx("assoc #{op}", text) do
    z = rec.public_send(a); z.load if pre; objs = tm.find(pick); objs += [tm.find(pick[0])] if dup
    want = case op
           when :assign then rec.public_send("#{a}=", objs); :set
           when :ids then rec.public_send("#{a.to_s.singularize}_ids=", objs.map(&:id)); :set
           when :append then z << objs; :add
           when :append2 then objs.each { z.push(_1) }; :add
           when :delete then objs = objs.uniq.select { cur.include?(_1.id) }; z.delete(*objs); :sub
           when :destroy then objs = objs.uniq.select { cur.include?(_1.id) }; z.destroy(*objs); :sub
           when :clear then z.clear; :none
           when :delete_all then z.delete_all; :none
           when :destroy_all then z.destroy_all; :none
           when :build_save then x = z.build; rec.save!; objs = [x]; :add
           when :belongs, :reparent then return if through || a == :pupils
             fkn = a == :posts ? :author : :post; objs = objs.uniq; objs.each { |c| op == :belongs ? c.update!(fkn => rec) : c.update!("#{fkn}_id" => rec.id) }; z.reset; :add end
    ids = objs.map(&:id)
    exp = case want
          when :set then through ? (dup ? nil : ids) : ids.uniq
          when :add then through ? cur + ids : (cur | ids)
          when :sub then cur - ids
          when :none then [] end
    [exp&.sort, z.map(&:id).sort, o.find(rec.id).public_send(a).ids.sort, z.size, counters_ok, rec.public_send(a).reset.size]
  end
  return if r.nil?
  if r.is_a?(Exception) then bad("assoc #{op} error", text, nil, r, SQL.dup); return; end
  exp, mem, db, size, ok, size2 = r
  bad("assoc #{op} db", text, exp, db, SQL.dup) if exp && exp != db
  bad("assoc #{op} memory", text, db, mem, SQL.dup) if mem != db
  bad("assoc #{op} size", text, db.size, [size, size2], SQL.dup) if size != db.size || size2 != db.size
  bad("assoc #{op} counters #{a}", text, [true] * 4, ok, SQL.dup) unless ok.all?
end
def upsert_round
  base = {}; mk = -> { { sku: %w[x y z].rnd, shop: 1 + R.rand(2), qty: sc, note: [nil, "n", "m"].rnd } }
  init = Array.new(4) { mk.() }.uniq { _1.values_at(:sku, :shop) }; rows = Array.new(1 + R.rand(4)) { mk.() }.uniq { _1.values_at(:sku, :shop) }
  opt = {}; opt[:unique_by] = %i[sku shop] unless A == "trilogy"
  kind = %i[insert upsert only only2].rnd; opt[:update_only] = :qty if kind == :only; opt[:update_only] = %i[note qty] if kind == :only2
  text = "init #{init} rows #{rows} #{kind}"
  r = tx("upsert #{kind}", text) do
    Stock.insert_all!(init); s = Stock.where(shop: 1); kind == :insert ? Stock.insert_all(rows, **opt) : Stock.upsert_all(rows, **opt)
    Stock.all.map { |x| [x.sku, x.shop, x.qty, x.note] }.sort_by { _1[0, 2] }
  end
  h = init.to_h { [_1.values_at(:sku, :shop), _1.values_at(:qty, :note)] }
  rows.each { |x| k = x.values_at(:sku, :shop); v = x.values_at(:qty, :note); h[k] = !h.key?(k) ? v : kind == :insert ? h[k] : kind == :only ? [v[0], h[k][1]] : v }
  w = h.map { |k, v| k + v }.sort_by { _1[0, 2] }
  bad("upsert #{kind}", text, w, r, SQL.dup) if r != w
end
n = 0
while Time.now - T0 < LIMIT
  fill if n % 40 == 0; n += 1
  case R.rand(10) when 0..5 then rel_round when 6..8 then assoc_round else upsert_round end
end
puts "RESULT #{A} seed #{SEED}: #{n} rounds #{CNT.inspect}\nRESULT kinds #{SEEN.inspect[0, 2500]}"
