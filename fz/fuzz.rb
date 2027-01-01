# frozen_string_literal: true
# Random relations against a plain evaluation in Ruby (three-valued logic).
require "active_record"; require "logger"; require "bigdecimal"
A = ENV.fetch("ADAPTER"); SEED = (ENV["SEED"] || rand(10**6)).to_i; R = Random.new(SEED); T0 = Time.now; LIMIT = (ENV["SECS"] || 240).to_i
ActiveRecord::Base.establish_connection(case A
  when "sqlite3" then { adapter: "sqlite3", database: ":memory:" }
  when "postgresql" then { adapter: "postgresql", host: "127.0.0.1", username: "postgres", password: "pw", database: "postgres" }
  else { adapter: A, host: "127.0.0.1", username: "root", password: "pw", database: "fuzz" } end)
ActiveRecord::Schema.verbose = false
ActiveRecord::Schema.define do
  create_table :rows, force: true do |t|
    t.integer :i, limit: 2; t.bigint :b; t.string :s; t.decimal :d, precision: 8, scale: 2; t.date :dt; t.datetime :ts, precision: 6; t.datetime :t0, precision: 0
    t.boolean :f; t.integer :e; t.float :x, limit: 53; t.binary :bin
  end
end
class Row < ActiveRecord::Base; self.table_name = "rows"; enum :e, { low: 0, mid: 1, high: 5 }; end
D0 = Date.new(2026, 3, 1); TS = Time.utc(2026, 3, 1, 12, 0, 0)
V = { i: [-32768, -1, 0, 1, 2, 7, 32767], b: [-2**63, -5, 0, 1, 2, 2**40, 2**63 - 1], s: ["", "0", "1", "a", "b", "z", "a'b", "10"],
      d: %w[-1.50 0 0.01 1 1.10 1.11 99999.99].map { |v| BigDecimal(v) }, dt: (0..5).map { |k| D0 + k }, ts: %w[0 0.000001 0.5 0.999999 1 60].map { |k| TS + Rational(k) },
      t0: [0, 1, 2, 60].map { |k| TS + k }, f: [true, false], e: %w[low mid high], x: [-1.5, 0.0, 0.1, 1.0, 2.5, 1e10], bin: ["\x00\xFF".b, "a".b, "".b] }
# values that are only asked for, not stored
Q = ENV["PLAIN"] ? Hash.new([]) : { i: [40000, -40000, 2**40, 2**70, "1", "7", 3], b: [2**63, -2**63 - 1, 2**80, "2"], s: ["A", "zz", "%", "_", "\\"], d: [BigDecimal("1.105"), BigDecimal("1.115"), 1, 2, BigDecimal("0.005")],
      dt: [D0 + 100, D0 - 100], ts: [TS + Rational(1, 2 * 10**6), TS - 1], t0: [TS + Rational(1, 2), TS + Rational(3, 2)], x: [3, 0.3], f: [], e: [], bin: ["b".b] }
ORD = %i[i b d dt ts t0 x]; COLS = V.keys
class Array; def rnd = self[R.rand(size)]; end
N = 40
Row.insert_all(Array.new(N) { COLS.to_h { |c| [c, R.rand < 0.25 ? nil : V[c].rnd] } })
ALL = Row.order(:id).to_a.freeze
ALL.each { |r| COLS.each { |c| v = r[c]; next if v.nil?; warn "stored #{c} #{v.inspect}" unless V[c].include?(v) } }
def cast(c, v)
  case c
  when :i, :b then v.is_a?(String) ? v.to_i : v
  when :d then BigDecimal(v.to_s).round(2, BigDecimal::ROUND_HALF_UP)
  when :ts then v.round(9).floor(6)
  when :t0 then v.floor(0)
  when :x then v.to_f
  else v end
end
def tnot(a) = a.nil? ? nil : !a
def tand(a, b) = (a == false || b == false) ? false : (a.nil? || b.nil? ? nil : true)
def tor(a, b) = (a == true || b == true) ? true : (a.nil? || b.nil? ? nil : false)
def val(c) = (R.rand < 0.3 && Q[c].any? ? Q[c] : V[c]).rnd
# one column condition: [hash value, predicate, equality?]
def cond(c)
  k = R.rand(10)
  if k < 3 then v = val(c); w = cast(c, v); [v, ->(r) { r[c].nil? ? nil : r[c] == w }]
  elsif k == 3 then [nil, ->(r) { r[c].nil? }]
  elsif k < 7 || !ORD.include?(c)
    vs = Array.new(R.rand(4)) { val(c) }; nl = R.rand < 0.3; ws = vs.map { cast(c, _1) }; arr = nl ? (vs + [nil]).shuffle(random: R) : vs
    [arr, ->(r) { r[c].nil? ? (nl ? true : (arr.empty? ? false : nil)) : ws.include?(r[c]) }]
  else
    lo, hi = val(c), val(c); (lo, hi = [lo, hi].map { _1.is_a?(String) ? _1.to_i : _1 }) if %i[i b].include?(c)
    case R.rand(4) when 0 then lo = nil when 1 then hi = nil else end
    lo, hi = hi, lo if lo && hi && lo > hi && R.rand < 0.8
    ex = R.rand < 0.5; rg = Range.new(lo, hi, ex); l2, h2 = lo && cast(c, lo), hi && cast(c, hi)
    p = ->(r) { v = r[c]
      next nil if v.nil? && (l2 || h2)
      (l2.nil? || v >= l2) && (h2.nil? || (ex ? v < h2 : v <= h2)) }
    if R.rand < 0.2 # a range in an array
      v = val(c); w = cast(c, v); return [[rg, v], ->(r) { tor(p.(r), r[c].nil? ? nil : r[c] == w) }] end
    [rg, p]
  end
end
def rel(depth = 0)
  if depth < 3 && R.rand < 0.55
    a, pa, ta = rel(depth + 1); 
    case R.rand(6)
    when 0, 1 then b, pb, tb = rel(depth + 1); return [a.or(b), ->(r) { tor(pa.(r), pb.(r)) }, "(#{ta}).or(#{tb})"]
    when 2 then b, pb, tb = rel(depth + 1); return [a.and(b), ->(r) { tand(pa.(r), pb.(r)) }, "(#{ta}).and(#{tb})"]
    when 3 then return [a.invert_where, ->(r) { tnot(pa.(r)) }, "(#{ta}).invert_where"]
    when 4 then b, pb, tb = rel(depth + 1); return [Row.where(id: a).or(Row.where.not(id: b)), ->(r) { tor(pa.(r) == true, pb.(r) != true) }, "where(id: #{ta}).or(where.not(id: #{tb}))"]
    else b, pb, tb = rel(depth + 1); return [Row.where(id: a).excluding(b), ->(r) { pa.(r) == true && pb.(r) != true }, "where(id: #{ta}).excluding(#{tb})"] end
  end
  cs = COLS.sample([1, 1, 2, 3].rnd, random: R); h = {}; ps = []
  cs.each { |c| v, p = cond(c); h[c] = v; ps << p }
  p = ->(r) { ps.map { _1.(r) }.reduce { |x, y| tand(x, y) } }
  t = h.map { |k, v| "#{k}: #{v.inspect}" }.join(", ")
  R.rand < 0.35 ? [Row.where.not(h), ->(r) { tnot(p.(r)) }, "where.not(#{t})"] : [Row.where(h), p, "where(#{t})"]
end
SEEN = Hash.new(0)
def bad(kind, text, want, got, sql = nil)
  k = kind + (got.is_a?(Exception) ? got.class.name + got.message[0, 60] : ""); SEEN[k] += 1
  return if SEEN[k] > 4
  puts "RESULT BAD #{kind} | #{text}\n   want #{want.inspect[0, 300]}\n   got  #{(got.is_a?(Exception) ? got.class.name + ": " + got.message : got.inspect)[0, 300]}\n   sql #{sql.to_s[0, 500]}"
end
def chk(kind, text, want, sql = nil)
  got = begin; yield; rescue StandardError => e; e; end
  bad(kind, text, want, got, sql) unless got.is_a?(Exception) ? false : got == want
  bad(kind, text, want, got, sql) if got.is_a?(Exception)
end
n = 0
while Time.now - T0 < LIMIT
  n += 1
  q, p, t = begin; rel; rescue StandardError => e; bad("build", "seed #{SEED} n #{n}", nil, e); next; end
  rows = ALL.select { p.(_1) == true }; sql = (q.to_sql rescue "?")
  chk("where", t, rows.map(&:id), sql) { q.order(:id).map(&:id) } 
  ids = rows.map(&:id)
  next if (q.order(:id).map(&:id) rescue nil) != ids
  chk("count", t, ids.size) { q.count }; chk("exists", t, ids.any?) { q.exists? }
  chk("many/one/none", t, [ids.size > 1, ids.size == 1, ids.empty?]) { [q.many?, q.one?, q.none?] }
  c = COLS.rnd; vs = rows.map { _1[c] }
  chk("pluck #{c}", t, vs) { q.order(:id).pluck(c) }
  chk("count #{c}", t, vs.compact.size) { q.count(c) }
  chk("distinct count #{c}", t, vs.compact.uniq.size) { q.distinct.count(c) }
  o = ORD.rnd; ov = rows.filter_map { _1[o] }
  chk("min/max #{o}", t, [ov.min, ov.max]) { [q.minimum(o), q.maximum(o)] }
  sm = %i[i b d].rnd; sv = rows.filter_map { _1[sm] }
  chk("sum #{sm}", t, sv.sum) { q.sum(sm) } unless sm == :b && sv.sum.abs >= 2**63 || (sm == :b && A == "sqlite3" && sv.any? { _1.abs > 2**62 })
  g = (COLS - [:x]).rnd
  chk("group #{g}", t, rows.group_by { _1[g] }.transform_values(&:size)) { q.group(g).count }
  chk("group max #{g} #{o}", t, rows.group_by { _1[g] }.transform_values { |z| z.filter_map { |r| r[o] }.max }) { q.group(g).maximum(o) }
  g2 = (COLS - [:x, g]).rnd
  chk("group2 #{g} #{g2}", t, rows.group_by { [_1[g], _1[g2]] }.transform_values { |z| z.filter_map { |r| r[sm] }.sum }) { q.group(g, g2).sum(sm) } if sm == :i || sm == :d
  # order, limit, offset
  dir = %i[asc desc].rnd; sorted = dir == :asc ? ids : ids.reverse; l, off = R.rand(6), R.rand(5); lt = "#{t}.order(id: #{dir}).limit(#{l}).offset(#{off})"
  lq = q.order(id: dir).limit(l).offset(off); w = sorted.drop(off).first(l)
  chk("limit", lt, w) { lq.map(&:id) }; chk("limit count", lt, w.size) { lq.count }; chk("limit ids", lt, w) { lq.ids }; chk("limit exists", lt, w.any?) { lq.exists? }
  chk("limit sum", lt, w.size) { lq.count(:id) }; chk("limit size/empty", lt, [w.size, w.empty?]) { z = lq.spawn; [z.size, z.empty?] }
  chk("limit many", lt, [w.size > 1, w.size == 1]) { [lq.spawn.many?, lq.spawn.one?] }
  chk("limit last", lt, [w.last, w.last(2), w.first, w.first(3), w[1], w[-2]]) { z = lq.spawn; [z.last&.id, z.last(2).map(&:id), z.first&.id, z.first(3).map(&:id), z.second&.id, z.second_to_last&.id] }
  chk("limit include", lt, ALL.first(6).map { w.include?(_1.id) }) { ALL.first(6).map { |r| lq.spawn.include?(r) } }
  chk("limit subquery", lt, w.sort) { Row.where(id: lq).order(:id).map(&:id) } unless A != "postgresql" && A != "sqlite3"
  chk("limit or", lt, (w | [ALL[0].id]).sort) { Row.where(id: lq).or(Row.where(id: ALL[0].id)).order(:id).ids } if A == "postgresql" || A == "sqlite3"
  chk("offset only", lt, sorted.drop(off)) { q.order(id: dir).offset(off).map(&:id) }
  chk("offset last", lt, sorted.drop(off).last(2)) { q.order(id: dir).offset(off).last(2).map(&:id) }
  chk("reverse", lt, sorted.reverse) { q.order(id: dir).reverse_order.ids }
  # batches
  bs = 1 + R.rand(7); od = [:asc, :desc].rnd; bw = od == :asc ? ids : ids.reverse; st, fi = [nil, ALL.rnd.id].rnd, [nil, ALL.rnd.id].rnd
  bw = bw.select { |z| (st.nil? || (od == :asc ? z >= st : z <= st)) && (fi.nil? || (od == :asc ? z <= fi : z >= fi)) }; bt = "#{t} batch #{bs} #{od} start #{st.inspect} finish #{fi.inspect}"
  chk("find_each", bt, bw) { a = []; q.find_each(batch_size: bs, order: od, start: st, finish: fi) { a << _1.id }; a }
  ur, ld = [true, false, nil].rnd, [true, false].rnd
  chk("in_batches range=#{ur.inspect} load=#{ld}", bt, bw) { a = []; q.in_batches(of: bs, order: od, start: st, finish: fi, use_ranges: ur, load: ld) { |z| a.concat(z.order(id: od).pluck(:id)) }; a }
  ql = R.rand(12); chk("in_batches limit #{ql} range=#{ur.inspect}", bt, bw.first(ql)) { a = []; q.limit(ql).in_batches(of: bs, order: od, start: st, finish: fi, use_ranges: ur, load: ld) { |z| a.concat(z.order(id: od).pluck(:id)) }; a }
  # cursor with two columns, without NULL
  cc = %i[i b d dt e s].rnd; q3 = q.where.not(cc => nil); r3 = rows.reject { _1[cc].nil? }; od2 = [:asc, :desc].rnd
  if cc != :s
    key = ->(r) { cc == :e ? Row.es[r.e] : r[cc] }; srt = r3.sort { |a, b| x = key.(a) <=> key.(b); x = -x if od == :desc; x.zero? ? (od2 == :desc ? b.id <=> a.id : a.id <=> b.id) : x }.map(&:id)
    chk("cursor #{cc} #{od} #{od2} range=#{ur.inspect} load=#{ld}", bt, srt) { a = []; q3.in_batches(of: bs, cursor: [cc, :id], order: [od, od2], use_ranges: ur, load: ld) { |z| a.concat(z.order(cc => od, :id => od2).pluck(:id)) }; a }
  end
  # in_order_of
  ov2 = (V[cc] + (R.rand < 0.4 ? [nil] : [])).sample(1 + R.rand(4), random: R); fl = R.rand < 0.5
  exp = rows.sort_by { |r| [ov2.index(r[cc]) || 99, r.id] }; exp = exp.select { |r| ov2.include?(r[cc]) } if fl
  chk("in_order_of #{cc} filter=#{fl}", "#{t} #{ov2.inspect}", exp.map(&:id)) { q.in_order_of(cc, ov2, filter: fl).order(:id).map(&:id) }
  # merge with other columns, unscope, rewhere
  m1, m2 = COLS.sample(2, random: R); v1, p1 = cond(m1); v2, p2 = cond(m2); v3, p3 = cond(m1)
  mt = "where(#{m1}: #{v1.inspect}) with #{m2}: #{v2.inspect}, #{m1}: #{v3.inspect}"
  e = ->(*ps) { ALL.select { |r| ps.map { _1.(r) }.reduce { |x, y| tand(x, y) } == true }.map(&:id) }
  chk("merge", mt, e.(p1, p2)) { Row.where(m1 => v1).merge(Row.where(m2 => v2)).order(:id).ids }
  chk("merge same", mt, e.(p3, p2)) { Row.where(m1 => v1, m2 => v2).merge(Row.where(m1 => v3)).order(:id).ids }
  chk("rewhere", mt, e.(p3, p2)) { Row.where(m1 => v1, m2 => v2).rewhere(m1 => v3).order(:id).ids }
  chk("unscope", mt, e.(p2)) { Row.where(m1 => v1, m2 => v2).unscope(where: m1).order(:id).ids }
  chk("merge not", mt, e.(->(r) { tnot(p3.(r)) }, p2)) { Row.where(m1 => v1, m2 => v2).merge(Row.where.not(m1 => v3)).order(:id).ids }
  chk("rewhere after not", mt, e.(p3, p2)) { Row.where.not(m1 => v1).where(m2 => v2).rewhere(m1 => v3).order(:id).ids }
  chk("unscope after not", mt, e.(p2)) { Row.where.not(m1 => v1).where(m2 => v2).unscope(where: m1).order(:id).ids }
  chk("unscope after nand", mt, e.(->(r) { tnot(tand(p1.(r), p2.(r))) })) { Row.where.not(m1 => v1, m2 => v2).unscope(where: m1).order(:id).ids }
  chk("tuple", mt, ALL.select { |r| [[1, 2], [0, 7]].include?([r.i, r.b]) }.map(&:id)) { Row.where([:i, :b] => [[1, 2], [0, 7]]).order(:id).ids } if n == 1
  chk("find_by", mt, e.(p1, p2).first) { Row.order(:id).find_by(m1 => v1, m2 => v2)&.id }
  chk("sole", mt, ids.size == 1 ? ids[0] : (ids.empty? ? :none : :more)) { begin; q.sole.id; rescue ActiveRecord::RecordNotFound; :none; rescue ActiveRecord::SoleRecordExceeded; :more; end }
end
puts "RESULT #{A} seed #{SEED}: #{n} relations, kinds #{SEEN.inspect[0, 1500]}"
