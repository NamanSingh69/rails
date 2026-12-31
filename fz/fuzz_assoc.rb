# frozen_string_literal: true
# Associations: lazy, preload, eager_load, joins, through, polymorphic, STI against plain Ruby.
require "active_record"; require "set"
A = ENV.fetch("ADAPTER"); SEED = (ENV["SEED"] || rand(10**6)).to_i; R = Random.new(SEED); T0 = Time.now; LIMIT = (ENV["SECS"] || 240).to_i
ActiveRecord::Base.establish_connection(case A
  when "sqlite3" then { adapter: "sqlite3", database: ":memory:" }
  when "postgresql" then { adapter: "postgresql", host: "127.0.0.1", username: "postgres", password: "pw", database: "postgres" }
  else { adapter: A, host: "127.0.0.1", username: "root", password: "pw", database: "fuzz" } end)
ActiveRecord::Schema.verbose = false; ActiveRecord.where_association_uses_subquery = true
def schema
  ActiveRecord::Schema.define do
    create_table(:authors, force: true) { |t| t.string :name; t.integer :grade; t.integer :mentor_id; t.integer :fav_id }
    create_table(:posts, force: true) { |t| t.string :type; t.integer :author_id; t.integer :score; t.boolean :pub; t.string :name }
    create_table(:comments, force: true) { |t| t.integer :post_id; t.integer :author_id; t.integer :score; t.string :name }
    create_table(:tags, force: true) { |t| t.string :name; t.integer :score }
    create_table(:taggings, force: true) { |t| t.integer :tag_id; t.string :taggable_type; t.integer :taggable_id; t.integer :score }
    create_table(:profiles, force: true) { |t| t.integer :author_id; t.integer :score; t.string :name }
    create_table(:rooms, force: true) { |t| t.string :name; t.integer :score }
    create_table(:authors_rooms, id: false, force: true) { |t| t.integer :author_id; t.integer :room_id }
  end
end
schema
class ApplicationRecord < ActiveRecord::Base; self.abstract_class = true; end
class Author < ApplicationRecord
  belongs_to :mentor, class_name: "Author", optional: true; has_many :pupils, class_name: "Author", foreign_key: :mentor_id
  belongs_to :fav, class_name: "Post", optional: true
  has_many :posts; has_many :pub_posts, -> { where(pub: true) }, class_name: "Post"; has_many :good_posts, -> { where(score: 2..).order(score: :desc, id: :desc) }, class_name: "Post"
  has_many :unpub_posts, -> { where.not(pub: true) }, class_name: "Post"; has_many :news
  has_many :comments; has_many :got_comments, through: :posts, source: :comments; has_many :good_comments, -> { where(score: 2..) }, through: :pub_posts, source: :comments
  has_many :commenters, -> { distinct }, through: :got_comments, source: :author; has_many :post_tags, through: :posts, source: :tags
  has_one :profile; has_one :mentor_profile, through: :mentor, source: :profile
  has_many :taggings, as: :taggable; has_many :tags, through: :taggings; has_and_belongs_to_many :rooms; has_many :room_mates, -> { distinct }, through: :rooms, source: :authors
end
class Post < ApplicationRecord
  belongs_to :author, optional: true; has_many :comments; has_many :taggings, as: :taggable; has_many :tags, through: :taggings; has_many :good_tags, -> { where(score: 2..) }, through: :taggings, source: :tag
  has_one :author_profile, through: :author, source: :profile; has_many :commenters, through: :comments, source: :author; has_many :strong_taggings, -> { where(score: 2..) }, as: :taggable, class_name: "Tagging"; has_many :strong_tags, through: :strong_taggings, source: :tag
end
class News < Post; end
class Flash < News; end
class Comment < ApplicationRecord; belongs_to :post, optional: true; belongs_to :author, optional: true; has_one :post_author, through: :post, source: :author; has_many :taggings, as: :taggable; has_many :tags, through: :taggings; end
class Tag < ApplicationRecord; has_many :taggings; has_many :posts, through: :taggings, source: :taggable, source_type: "Post"; has_many :authors, through: :taggings, source: :taggable, source_type: "Author"; has_many :post_authors, through: :posts, source: :author; end
class Tagging < ApplicationRecord; belongs_to :tag, optional: true; belongs_to :taggable, polymorphic: true, optional: true; end
class Profile < ApplicationRecord; belongs_to :author, optional: true; end
class Room < ApplicationRecord; has_and_belongs_to_many :authors; end
class Seat < ApplicationRecord; self.table_name = "authors_rooms"; self.primary_key = nil; end
class Array; def rnd = self[R.rand(size)]; end
def nm = [nil, "a", "b", "c"].rnd
def sc = [nil, 0, 1, 2, 3, 3].rnd
def fk(n) = R.rand < 0.12 ? nil : 1 + R.rand(n + 1)
def fill
  schema
  na, np, nc, nt = 6, 9, 14, 4
  Author.insert_all((1..na).map { |i| { id: i, name: nm, grade: sc, mentor_id: fk(na), fav_id: fk(np) } })
  Post.insert_all((1..np).map { |i| { id: i, type: [nil, nil, "News", "Flash"].rnd, author_id: fk(na), score: sc, pub: [true, false, nil].rnd, name: nm } })
  Comment.insert_all((1..nc).map { |i| { id: i, post_id: fk(np), author_id: fk(na), score: sc, name: nm } })
  Tag.insert_all((1..nt).map { |i| { id: i, name: nm, score: sc } })
  Tagging.insert_all((1..16).map { |i| { id: i, tag_id: fk(nt), taggable_type: ["Post", "Author", "Comment"].rnd, taggable_id: 1 + R.rand(9), score: sc } })
  Profile.insert_all((1..na).to_a.sample(4, random: R).each_with_index.map { |a, i| { id: i + 1, author_id: a, score: sc, name: nm } })
  Room.insert_all((1..3).map { |i| { id: i, name: nm, score: sc } })
  Seat.insert_all((1..na).to_a.product((1..3).to_a).select { R.rand < 0.4 }.map { |a, b| { author_id: a, room_id: b } })
end
SEEN = Hash.new(0)
def bad(kind, text, want, got, sql = nil)
  k = kind + (got.is_a?(Exception) ? " " + got.class.name + got.message[0, 70] : ""); SEEN[k] += 1; return if SEEN[k] > 2
  puts "RESULT BAD #{kind} | #{text}\n   want #{want.inspect[0, 400]}\n   got  #{(got.is_a?(Exception) ? got.class.name + ": " + got.message + " " + got.backtrace.grep(/active/).first(3).join(" ") : got.inspect)[0, 700]}\n   sql #{sql.to_s[0, 900]}"
end
def chk(kind, text, want, sql = nil)
  got = begin; yield; rescue StandardError => e; e; end
  bad(kind, text, want, got, sql.respond_to?(:call) ? (sql.call rescue "?") : sql) if got.is_a?(Exception) || got != want
end
KL = [Author, Post, Comment, Tag, News]
def refl(k, nopoly = true) = k.reflect_on_all_associations.reject { |r| (nopoly && r.polymorphic?) || r.name.to_s =~ /authors_rooms|HABTM/ }
def tree(k, d, nopoly)
  as = refl(k, nopoly).map(&:name)
  Array.new(1 + R.rand(2)) { as.rnd }.uniq.to_h { |n| r = k.reflect_on_association(n); [n, d > 0 && !r.polymorphic? && R.rand < 0.6 ? tree(r.klass, d - 1, nopoly) : {}] }
end
# what a record and its tree contain, collections as sorted lists
def dump(r, t) = r && [r.class.name, r.id, t.map { |n, s| x = r.public_send(n); x.respond_to?(:to_ary) ? x.to_a.map { dump(_1, s) }.sort_by(&:inspect) : dump(x, s) }]
def cond(k)
  c = (k.column_names & %w[name score grade pub]).rnd
  return ["id", 1..3, false, ->(x) { (1..3).cover?(x.id) }] unless c
  v = case c when "name" then [nil, "a", %w[a b], [nil, "c"]].rnd when "pub" then [true, false, nil, [true, nil]].rnd else [nil, 1, 2.., ..1, [0, 3], [nil, 2]].rnd end
  neg = R.rand < 0.3
  m = ->(x) { y = x[c]; case v when nil then y.nil? when Array then y.nil? ? (v.include?(nil) ? true : nil) : v.include?(y) when Range then y.nil? ? nil : v.cover?(y) else y.nil? ? nil : y == v end }
  [c, v, neg, ->(x) { z = m.(x); neg ? (z.nil? ? false : !z) : z == true }]
end
def app(q, c, v, neg) = neg ? q.where.not(c => v) : q.where(c => v)
def flat(r, path) = path.reduce([r]) { |xs, n| xs.flat_map { |x| z = x.public_send(n); z.respond_to?(:to_ary) ? z.to_a : [z].compact } }
n = 0; fill
while Time.now - T0 < LIMIT
  n += 1; fill if n % 25 == 0
  k = KL.rnd; q = k.all; t = k.name; ps = []
  if R.rand < 0.6 then c, v, neg, p = cond(k); q = app(q, c, v, neg); t += ".where#{neg ? ".not" : ""}(#{c}: #{v.inspect})"; ps << p end
  base = k.order(:id).to_a.select { |r| ps.all? { _1.(r) } }; dir = %i[asc desc].rnd; base.reverse! if dir == :desc
  l, off = nil, nil; if R.rand < 0.4 then l = 1 + R.rand(4); off = [nil, 1, 2].rnd; base = base.drop(off || 0).first(l) end
  qq = ->(x) { x = x.order(id: dir); x = x.limit(l) if l; x = x.offset(off) if off; x }; tt = "#{t} #{dir} limit #{l.inspect} offset #{off.inspect}"
  tr = tree(k, 2, false); lazy = begin; base.map { dump(_1, tr) }; rescue StandardError => e; bad("lazy", "#{tt} #{tr}", nil, e); next; end
  chk("preload", "#{tt} #{tr}", lazy) { qq.(q).preload(tr).map { dump(_1, tr) } }
  chk("includes", "#{tt} #{tr}", lazy) { qq.(q).includes(tr).map { dump(_1, tr) } }
  tr = tree(k, 2, true); fresh = k.where(id: base.map(&:id)).index_by(&:id); lazy = base.map { dump(fresh[_1.id], tr) }; e = q.eager_load(tr)
  chk("eager_load", "#{tt} #{tr}", lazy, -> { qq.(e).to_sql }) { qq.(e).map { dump(_1, tr) } }
  chk("eager count", "#{tt} #{tr}", base.size) { qq.(e).count }
  chk("eager ids", "#{tt} #{tr}", base.map(&:id)) { qq.(e).ids }
  chk("eager exists", "#{tt} #{tr}", base.any?) { qq.(e).exists? }
  chk("eager size", "#{tt} #{tr}", [base.size, base.empty?, base.size > 1]) { z = qq.(e); [z.size, z.empty?, z.many?] }
  chk("eager last", "#{tt} #{tr}", [base.first&.id, base.last&.id]) { [qq.(e).first&.id, qq.(e).last&.id] }
  # one path of associations
  path = []; kk = k; (1 + R.rand(2)).times { r = refl(kk).rnd; path << r.name; kk = r.klass }
  nest = path.reverse.reduce(nil) { |a, b| a ? { b => a } : b }; full = k.order(:id).to_a.select { |r| ps.all? { _1.(r) } }; pt = "#{t} path #{path}"; joined = full.to_h { |r| [r.id, flat(r, path)] }
  dist = path.any? { |x| %i[commenters room_mates].include?(x) }
  want = joined.flat_map { |i, xs| [i] * xs.size }.tally
  chk("joins", pt, dist ? want.keys.sort : want) { z = q.joins(nest).pluck(:id).tally; dist ? z.keys.sort : z }
  chk("left_joins", pt, joined.keys) { q.left_joins(nest).order(:id).pluck(:id).uniq }
  c2, v2, ng2, p2 = cond(kk)
  if path.size == 1
    nme = path[0]; r = k.reflect_on_association(nme)
    if kk.table_name != k.table_name && !r.options[:through]
      m2 = app(kk.all, c2, v2, ng2); want = joined.select { |_, xs| xs.any? { p2.(_1) } }.keys
      chk("joins merge", "#{pt} merge #{c2} #{v2.inspect} neg #{ng2}", want, -> { q.joins(nme).merge(m2).to_sql }) { q.joins(nme).merge(m2).distinct.order(:id).ids }
    end
    chk("missing", "#{t}.where.missing(#{nme})", joined.select { |_, x| x.empty? }.keys, -> { q.where.missing(nme).to_sql }) { q.where.missing(nme).order(:id).ids }
    chk("associated", "#{t}.where.associated(#{nme})", joined.reject { |_, x| x.empty? }.keys.sort, -> { q.where.associated(nme).to_sql }) { q.where.associated(nme).order(:id).ids }
    hit = joined.select { |_, x| x.any? { |z| p2.(z) } }.keys
    chk("associated block", "#{t}.where.associated(#{nme}) #{c2} #{v2.inspect} #{ng2}", hit, -> { q.where.associated(nme) { app(self, c2, v2, ng2) }.to_sql }) { q.where.associated(nme) { app(self, c2, v2, ng2) }.order(:id).ids }
    chk("missing block", "#{t}.where.missing(#{nme}) #{c2} #{v2.inspect} #{ng2}", joined.keys - hit, -> { q.where.missing(nme) { app(self, c2, v2, ng2) }.to_sql }) { q.where.missing(nme) { app(self, c2, v2, ng2) }.order(:id).ids }
    if full.any? && r.collection? && (rec = full.rnd)
      cl = rec.public_send(nme).to_a; get = -> { rec.class.find(rec.id).public_send(nme) }; a = get.(); u = "#{k}.find(#{rec.id}).#{nme}"
      chk("coll", u, [cl.size, cl.any?, cl.size, cl.map(&:id).sort, cl.map(&:id).sort]) { [get.().count, get.().exists?, get.().size, get.().ids.sort, get.().pluck(:id).sort] }
      sel = cl.select { p2.(_1) }; chk("coll where", "#{u} #{c2} #{v2.inspect} #{ng2}", [sel.map(&:id).sort, sel.size], -> { app(a, c2, v2, ng2).to_sql }) { z = app(a, c2, v2, ng2); [z.map(&:id).sort, z.count] }
      o = r.klass.order(:id).to_a; chk("coll include", u, o.map { cl.include?(_1) }) { o.map { a.include?(_1) } }
      chk("coll or", "#{u} #{c2} #{v2.inspect} #{ng2} or id 1", (sel.map(&:id) | cl.map(&:id).select { _1 == 1 }).sort, -> { app(a, c2, v2, ng2).or(a.where(id: 1)).to_sql }) { app(a, c2, v2, ng2).or(a.where(id: 1)).map(&:id).uniq.sort }
      chk("coll first/last", u, cl.map(&:id).minmax) { [a.reorder(:id).first&.id, a.reorder(:id).last&.id] }
      chk("coll sub", u, cl.map(&:id).uniq.sort) { r.klass.where(id: a).order(:id).ids }
      ex = refl(r.klass).rnd.name; chk("coll eager", "#{u}.eager_load(#{ex})", cl.map(&:id).sort, -> { a.eager_load(ex).to_sql }) { a.eager_load(ex).to_a.map(&:id).sort } unless cl.uniq.size != cl.size
    end
  end
end
puts "RESULT #{A} seed #{SEED}: #{n} rounds, kinds #{SEEN.sort_by { -_2 }.to_h.inspect[0, 3000]}"
