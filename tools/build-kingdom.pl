#!/usr/bin/env perl
# =====================================================================
#  敵鯖ページ生成スクリプト（MightPulse API）
#
#  使い方:
#     perl tools/build-kingdom.pl <kid> <出力ファイル> [対戦期間ラベル] [--reset-baseline]
#  例:
#     perl tools/build-kingdom.pl 1909 event-kingdom-xxxx.html "10/5週"
#
#  ・サーバー概要は自軍（1899）と横並びで比較表示します
#  ・初回実行時のデータを「初期版」として data/kingdom-<kid>-baseline.json に保存し、
#    2回目以降は初期版を据え置いたまま最新版だけ更新します
#  ・初期版を取り直したいときは --reset-baseline を付けて実行してください
#  ・競技場TOP10の英雄・装備もページに出します。既存ページの競技場欄だけ更新したいときは
#    --arena-only を付けると、<!-- arena:start --> 〜 <!-- arena:end --> の間だけ差し替えます
#     例: perl tools/build-kingdom.pl 1909 event-kingdom-1909.html --arena-only
#
#  APIキーは ~/.mightpulse_key から読み込みます（リポジトリには入れない）
# =====================================================================
use strict;
use warnings;
use utf8;
use JSON::PP;
use POSIX qw(strftime);
use Encode qw(decode);
use File::Path qw(make_path);

binmode(STDOUT, ':encoding(UTF-8)');
binmode(STDERR, ':encoding(UTF-8)');

my @args = @ARGV;
my $reset      = grep { $_ eq '--reset-baseline' } @args;
my $arena_only = grep { $_ eq '--arena-only' } @args;
@args = grep { $_ ne '--reset-baseline' && $_ ne '--arena-only' } @args;

my $kid  = shift @args or die "kid を指定してください（例: 1909）\n";
die "kid は数字で指定してください（例: 1909）\n" unless $kid =~ /^\d+$/;
my $out  = shift @args or die "出力ファイルを指定してください\n";
my $term = shift @args // '';
$term = decode('UTF-8', $term) unless utf8::is_utf8($term);

my $keyfile = "$ENV{HOME}/.mightpulse_key";
open(my $kf, '<', $keyfile) or die "APIキーが読めません: $keyfile\n";
my $key = <$kf>; close $kf; $key =~ s/\s+$//;

# APIの英雄名（英語）→ サイトの日本語表記。
# image/<日本語名>.webp があればその画像を、無ければAPIのアイコンを使う
my %HERO_JA = (
    'Amadeus' => 'アマデウス',  'Zoe'     => 'ゾーイ',    'Eric'    => 'エリック',
    'Perla'   => 'ペーラ',      'Marin'   => 'マリン',    'Jaeger'  => 'イェーガー',
    'Petra'   => 'ペーラ',      'Marlin'  => 'マリン',    # APIの実際の表記
    'Hilde'   => 'ヒルデ',      'Jabel'   => 'ジェベル',  'Saro'    => 'サロ',
    'Saul'    => 'サロ',        # APIの実際の表記
    'Helga'   => 'ヘルガ',      'Howard'  => 'ハワード',  'Chenko'  => 'チェンコ',
    'Alcar'   => 'アルカ',      # 4世代（APIの実際の表記）
    'Margot'  => 'マーゴ',      'Rosa'    => 'ローザ',    # 4世代（APIの実際の表記）
);

my $API       = 'https://api.mightpulse.com/v1';
my $FLAG_BASE = 'https://mightpulse.com';
my $OUR_KID   = 1899;                                  # 自軍サーバー（CGY）
my $BASELINE  = "data/kingdom-$kid-baseline.json";     # 初期版の保存先

# ---------- 共通ユーティリティ ----------
sub api {
    my ($path) = @_;
    # シェルを通さずに curl を起動する（APIから受け取った値がコマンドとして解釈されないように）
    open(my $fh, '-|', 'curl', '-s', '--max-time', '30',
         '-H', "Authorization: Bearer $key", "$API$path")
        or die "curl を起動できません: $!\n";
    my $json = do { local $/; <$fh> };
    close $fh;
    die "APIリクエスト失敗: $path\n" unless $json;
    my $d = eval { decode_json($json) };
    die "JSONの解析に失敗: $path\n" unless $d;
    die "APIエラー: $path → " . ($d->{error} // '不明') . "\n" unless $d->{ok};
    return $d;
}
# 古代の試練（その日の1撃の最大ダメージ順）。公式APIには無いので、MightPulse の公開ページ用データから読む。
# APIキーは送らない。取れなかったときは undef を返し、ページ全体の生成は止めない。
sub fetch_trial {
    my ($id, $limit) = @_;
    for my $try (1 .. 3) {
        sleep 5 if $try > 1;
        open(my $fh, '-|', 'curl', '-s', '--max-time', '30', "$FLAG_BASE/api/kingdoms/$id/ancient-trial/live") or return undef;
        my $json = do { local $/; <$fh> };
        close $fh;
        my $d = eval { decode_json($json // '') };
        next unless ref $d eq 'HASH' && $d->{ok} && ref $d->{rows} eq 'ARRAY' && @{ $d->{rows} };
        my @rows = grep { num0($_->{rank}) >= 1 && num0($_->{rank}) <= $limit } @{ $d->{rows} };
        print "   古代の試練の対象日: $d->{day}\n" if ($d->{day} // '') =~ /^[\d-]+$/;
        # 使う項目だけ残し、ダメージはほかの部門と同じ score に入れる
        return [ map { { rank => $_->{rank}, score => num0($_->{damage}), alliance_abbr => $_->{abbr}, nick_name => $_->{name}, avatar_url => $_->{avatar_url} } } @rows ];
    }
    return undef;
}
sub fmt {
    my ($n) = @_;
    return '—' unless defined $n;
    return sprintf('%.1fB', $n / 1_000_000_000) if $n >= 1_000_000_000;
    return sprintf('%.1fM', $n / 1_000_000)     if $n >= 1_000_000;
    return scalar reverse join(',', unpack('(A3)*', reverse int($n)));
}
sub esc {
    my ($s) = @_;
    return '' unless defined $s;
    $s =~ s/&/&amp;/g; $s =~ s/</&lt;/g; $s =~ s/>/&gt;/g; $s =~ s/"/&quot;/g;
    return $s;
}
sub val    { my ($s) = @_; return (defined $s && $s ne '') ? esc($s) : '—'; }
# APIの数値項目は、数字のときだけそのまま出す（それ以外は「—」／計算用は 0）
sub num    { my ($n) = @_; return (defined $n && $n =~ /^-?\d+$/) ? $n : '—'; }
sub num0   { my ($n) = @_; return (defined $n && $n =~ /^-?\d+$/) ? $n : 0; }

# APIは絶対URL（CDN）と相対パス（/assets/...）の両方を返すので、相対ならドメインを補う
sub abs_url {
    my ($u) = @_;
    return '' unless defined $u && $u ne '';
    return $u if $u =~ m{^https?://};   # すでに絶対URL
    return $u unless $u =~ m{^/};       # サイト内の相対パス（image/... など）はそのまま
    return $FLAG_BASE . $u;             # APIの相対パス（/assets/...）だけドメインを補う
}
# 画像タグ（読み込めなければ自動で消える）
sub img_tag {
    my ($u) = @_;
    my $src = abs_url($u);
    return '' unless $src;
    return qq{<img class="mk" src="@{[esc $src]}" alt="" loading="lazy" onerror="this.remove()">};
}

# 英雄セル：日本語名 ＋ 画像（サイト内の画像を優先、無ければAPIのアイコン）
sub hero_cell {
    my ($r) = @_;
    my $en = $r->{hero_name};
    return '—' unless defined $en && $en ne '';
    my $ja  = $HERO_JA{$en} // $en;
    # サイト内に日本語名の画像があればそれを優先、無ければAPIのアイコン
    my $img = (-f "image/$ja.webp") ? img_tag("image/$ja.webp") : img_tag($r->{hero_icon});
    return $img . esc($ja);
}
sub medal  { my $r = num0(shift); return $r == 1 ? '🥇' : $r == 2 ? '🥈' : $r == 3 ? '🥉' : $r; }
sub toprow { my $r = num0(shift); return ($r >= 1 && $r <= 3) ? qq{ class="top$r"} : ''; }
sub when   { my $t = shift; return $t ? strftime('%Y/%m/%d %H:%M', localtime(int($t))) : '—'; }

# ---------- 取得する部門 ----------
my @BOARDS = (
    { key => 'personal_power', icon => '💪', label => '個人総力',   unit => '戦力'   },
    { key => 'mystic_trial',   icon => '🗺️', label => '秘境の試練', unit => 'スコア' },
    { key => 'ancient_trial',  icon => '🏺', label => '古代の試練', unit => 'ダメージ', trial => 1 },
    { key => 'radiant_spire',  icon => '✨', label => '輝光の塔',   unit => 'ステージ', stage => 1 },
    { key => 'single_hero',    icon => '🦸', label => '英雄総力',   unit => '戦力'   },
    { key => 'alliance_power', icon => '🏰', label => '同盟総力',   unit => '戦力'   },
);

# ---------- ランキング表を1つ描画 ----------
sub render_board {
    my ($meta, $rows, $indent) = @_;
    my $pad = ' ' x $indent;
    my $body = '';

    # 取得できなかった部門は、空の表ではなくその旨を出す
    return qq{$pad<details class="acc">\n$pad  <summary>$meta->{icon} $meta->{label}</summary>\n$pad  <div class="acc-body"><p>取得できませんでした</p></div>\n$pad</details>\n\n} unless $rows;

    if ($meta->{kind} && $meta->{kind} eq 'alliance') {
        for my $r (@$rows) {
            my $img = img_tag($r->{flag_url});
            $body .= sprintf(
                qq{%s        <tr%s><td class="rk">%s</td><td class="num">%s</td><td class="who">%s<span class="al-tag">%s</span></td><td class="who name-cell">%s</td><td class="who name-cell">%s</td><td class="num">%s</td></tr>\n},
                $pad, toprow($r->{rank}), medal($r->{rank}), fmt($r->{score}),
                $img, val($r->{abbr}), val($r->{name}), val($r->{leader_name}), num($r->{member_count})
            );
        }
        return <<"HTML";
$pad<details class="acc">
$pad  <summary>$meta->{icon} $meta->{label}</summary>
$pad  <div class="acc-body">
$pad    <div class="table-wrap">
$pad      <table class="rank-table">
$pad        <thead>
$pad          <tr><th>順位</th><th>$meta->{unit}</th><th>同盟</th><th class="name-cell">同盟名</th><th class="name-cell">盟主</th><th>人数</th></tr>
$pad        </thead>
$pad        <tbody>
$body$pad        </tbody>
$pad      </table>
$pad    </div>
$pad  </div>
$pad</details>

HTML
    }

    # 英雄名を持つ部門（英雄総力）はプレイヤーの次に「英雄」列を出す
    my $has_hero = grep { defined $_->{hero_name} && $_->{hero_name} ne '' } @$rows;
    # 輝光の塔のスコアは「60654 → 66-4」「60690 → 69-10」のようにステージ表記に直す（MightPulse の表示と同じ）
    my $score = $meta->{stage}
        ? sub { my $s = num0(shift) % 10000; return $s % 10 ? (int($s / 10) + 1) . q{-} . ($s % 10) : int($s / 10) . q{-10}; }
        : \&fmt;

    for my $r (@$rows) {
        my $av = img_tag($r->{avatar_url});
        my $hero = $has_hero ? qq{<td class="who name-cell">@{[hero_cell($r)]}</td>} : '';
        $body .= sprintf(
            qq{%s        <tr%s><td class="rk">%s</td><td class="num">%s</td><td class="who"><span class="al-tag">%s</span></td><td class="who name-cell">%s%s</td>%s</tr>\n},
            $pad, toprow($r->{rank}), medal($r->{rank}), $score->($r->{score}),
            val($r->{alliance_abbr}), $av, val($r->{nick_name}), $hero
        );
    }
    my $hero_th = $has_hero ? '<th class="name-cell">英雄</th>' : '';
    return <<"HTML";
$pad<details class="acc">
$pad  <summary>$meta->{icon} $meta->{label}</summary>
$pad  <div class="acc-body">
$pad    <div class="table-wrap">
$pad      <table class="rank-table">
$pad        <thead>
$pad          <tr><th>順位</th><th>$meta->{unit}</th><th>同盟</th><th class="name-cell">プレイヤー</th>$hero_th</tr>
$pad        </thead>
$pad        <tbody>
$body$pad        </tbody>
$pad      </table>
$pad    </div>
$pad  </div>
$pad</details>

HTML
}

# ---------- 競技場（英雄装備） ----------
my %SLOT_JA  = (Helmet => '兜', Gloves => '手袋', Armor => '鎧', Boots => '靴');
# 装備アイコン image/gear/<兵種>_<部位>.webp、専用装備は image/exclusive/<日本語名>.webp
my %GEAR_TROOP = (1 => '歩兵', 2 => '騎兵', 3 => '弓兵');
my %GEAR_PART  = (Helmet => '頭', Gloves => '腕', Armor => '胴', Boots => '足');

# アイコン画像があればimgタグ、無ければ文字ラベル
sub gear_icon {
    my ($path, $label) = @_;
    return -f $path
        ? qq{<img class="ag-ic" src="@{[esc $path]}" alt="@{[esc $label]}" loading="lazy">}
        : qq{<span class="ag-slot">@{[esc $label]}</span>};
}

# 競技場ランキングTOP10と、各プレイヤーの英雄5体を取得
sub fetch_arena {
    print "競技場ランキングを取得中...\n";
    my $board = api("/kingdoms/$kid/ranks?board=coliseum&limit=10")->{boards}[0];
    my @rows = @{ $board->{rows} || [] };
    # プレイヤーIDが数字でなければ問い合わせない（URLに想定外の文字を入れないため）
    my $fetch = sub {
        my $id = shift;
        return undef unless defined $id && $id =~ /^\d+$/;
        return eval { api("/players/$id?include=heroes") };
    };
    my %res;
    for my $r (@rows) {
        print "  英雄情報を取得中: $r->{nick_name}...\n";
        $res{$r->{governor_id}} = $fetch->($r->{governor_id});
    }
    # API側にキャッシュが無いプレイヤーは初回が30秒を超えて失敗しやすい。
    # 1回目のリクエストでキャッシュは作られるので、失敗した分だけ取り直す
    for my $try (1 .. 2) {
        my @ng = grep { !$res{$_->{governor_id}} } @rows;
        last unless @ng;
        print "  取得できなかった ", scalar(@ng), " 人を再取得します（$try 回目）...\n";
        sleep 5;
        $res{$_->{governor_id}} = $fetch->($_->{governor_id}) for @ng;
    }
    my @players;
    for my $r (@rows) {
        my $p = $res{$r->{governor_id}};
        my $h = $p ? $p->{heroes} : undef;
        push @players, {
            row    => $r,
            heroes => (ref $h eq 'ARRAY') ? $h : undef,
            note   => !$p ? '取得できませんでした' : (ref $h eq 'HASH' && $h->{hidden}) ? '英雄情報は非公開です' : '',
        };
    }
    return \@players;
}

# 装備1部位のバッジ。赤装備は100を超えた分を「+」で出す（ゲーム内の表示と同じ）
sub gear_badge {
    my ($g) = @_;
    my $enh  = num0($g->{enhancement_level});
    my $rf   = num0($g->{refine_level});
    my $plus = $g->{red} ? $enh - 100 : $enh;
    $plus = 0 if $plus < 0;
    my $cls  = $g->{red} ? 'g-red' : 'g-gold';
    my $slot = $SLOT_JA{ $g->{slot} // '' } // $g->{slot} // '?';
    my $tip  = esc("$slot：" . ($g->{red} ? '赤装備' : '神話装備') . " 強化$enh／精錬Lv$rf");
    my $troop = $GEAR_TROOP{ $g->{troop} // 0 } // '';
    my $part  = $GEAR_PART{ $g->{slot} // '' } // '';
    my $icon  = gear_icon("image/gear/${troop}_$part.webp", $slot);
    return qq{<span class="ag $cls" title="$tip">$icon<b>+$plus</b><span class="ag-lv">Lv$rf</span></span>};
}

# 英雄1体のカード
sub hero_card {
    my ($h) = @_;
    my $ja   = $HERO_JA{ $h->{name} // '' } // $h->{name} // '?';
    my $face = (-f "image/$ja.webp") ? "image/$ja.webp" : abs_url($h->{icon});
    my $gear = $h->{gear} || [];
    my $n     = $h->{stars} // 0;
    my $stars = $n <= 5 ? ('★' x $n) . ('☆' x (5 - $n)) : esc($h->{star_label});
    my $skill = join('', map { '<b>' . num($_->{level}) . '</b>' } @{ $h->{skill_levels} || [] }) || '—';
    my $ex_ic = gear_icon("image/exclusive/$ja.webp", '専用');
    my $exlv  = num($h->{exclusive_gear_level});
    my $ex    = defined $h->{exclusive_gear_level}
        ? qq{<span class="ag g-ex" title="専用装備 Lv$exlv">$ex_ic<b>+$exlv</b></span>}
        : qq{<span class="ag g-none" title="専用装備なし">$ex_ic<b>—</b></span>};
    my $badges = join('', $ex, map { gear_badge($_) } sort { ($a->{sid} // 0) <=> ($b->{sid} // 0) } @$gear);
    return <<"HTML";
            <div class="ah">
              <div class="ah-face"><img src="@{[esc $face]}" alt="@{[esc $ja]}" loading="lazy" onerror="this.remove()"><span class="ah-lv">Lv.@{[num($h->{level})]}</span></div>
              <div class="ah-body">
                <p class="ah-name">@{[esc $ja]}<span class="ah-star">$stars</span></p>
                <p class="ah-skill">スキル $skill</p>
                <div class="ah-gear">$badges</div>
              </div>
            </div>
HTML
}

# 競技場セクション全体（マーカー付き）
sub render_arena {
    my ($players) = @_;
    my $now  = strftime('%Y/%m/%d %H:%M', localtime);
    my $body = '';
    for my $p (@$players) {
        my $r  = $p->{row};
        my $av = img_tag($r->{avatar_url});
        my $rec = (defined $r->{score_label} && $r->{score_label} ne '') ? qq{<span class="ar-rec">戦績 @{[esc $r->{score_label}]}</span>} : '';
        my $cards = $p->{heroes} && @{ $p->{heroes} }
            ? join('', map { hero_card($_) } sort { ($a->{position} // 0) <=> ($b->{position} // 0) } @{ $p->{heroes} })
            : qq{            <p class="wip">@{[ $p->{note} || '英雄情報がありません' ]}</p>\n};
        $body .= <<"HTML";
      <details class="acc ar-acc">
        <summary><span class="ar-rk">@{[medal($r->{rank})]}</span>$av<span class="ar-name">@{[val($r->{nick_name})]}</span><span class="al-tag">@{[val($r->{alliance_abbr})]}</span><span class="ar-score">@{[fmt($r->{score})]}</span>$rec</summary>
        <div class="acc-body">
          <div class="ah-list">
$cards          </div>
        </div>
      </details>
HTML
    }
    $body = qq{      <p class="wip">競技場のデータを取得できませんでした。</p>\n} unless @$players;
    return <<"HTML";
    <!-- arena:start -->
    <section class="card">
      <h2>🏆 英雄装備-競技場</h2>
      <p class="mini-note">競技場ランキング TOP10 の英雄5体と装備です。名前をタップで開閉できます。<br>
         <span class="ag g-red"><b>+39</b><span class="ag-lv">Lv13</span></span> 赤装備（100を超えた強化値／精錬Lv）
         <span class="ag g-gold"><b>+100</b><span class="ag-lv">Lv7</span></span> 神話装備（強化値／精錬Lv）<br>
         ※英雄はAPIに登録されている5体で、競技場の防衛編成と並び順や顔ぶれが違う場合があります。<br>
         更新日時：$now 時点（MightPulse API）</p>
$body    </section>
    <!-- arena:end -->
HTML
}

# --arena-only：既存ページの競技場欄だけ差し替えて終了
if ($arena_only) {
    my $arena = render_arena(fetch_arena());
    open(my $in, '<:encoding(UTF-8)', $out) or die "読めません: $out\n";
    my $page = do { local $/; <$in> }; close $in;
    $page =~ s/[ \t]*<!-- arena:start -->.*?<!-- arena:end -->\n?/$arena/s
        or die "$out に <!-- arena:start --> 〜 <!-- arena:end --> がありません\n";
    # サーバー概要の更新日時も、ページを更新した時刻にそろえる
    my $now = strftime('%Y/%m/%d %H:%M', localtime);
    $page =~ s/(優勢です。)(?:データ取得|更新日時)：\S+ \S+ 時点/$1更新日時：$now 時点/;
    open(my $fh, '>:encoding(UTF-8)', $out) or die "書き込めません: $out\n";
    print $fh $page; close $fh;
    print "\n✅ 競技場欄を更新しました: $out\n";
    exit 0;
}

# ---------- 最新データの取得 ----------
print "王国情報を取得中（kid=$kid）...\n";
my $k = api("/kingdoms/$kid")->{kingdom};

my $captured;
my %latest;
for my $b (@BOARDS) {
    print "ランキング取得中: $b->{label}...\n";
    if ($b->{trial}) {
        $b->{kind} = 'player';
        my $rows = fetch_trial($kid, 10);
        if ($rows) { $latest{ $b->{key} } = $rows; }
        else       { print "⚠️ $b->{label}: 取得できませんでした\n"; }
        next;
    }
    my $board = api("/kingdoms/$kid/ranks?board=$b->{key}&limit=10")->{boards}[0];
    $b->{kind} = $board->{kind} || 'player';
    $latest{ $b->{key} } = $board->{rows} || [];
    $captured //= $board->{captured_at};
}

# ---------- 初期版（スナップショット）の読み込み／保存 ----------
my $snapshot = {
    captured_at => $captured,
    kind        => { map { $_->{key} => $_->{kind} } @BOARDS },
    boards      => \%latest,
};

my $baseline;
if (-f $BASELINE && !$reset) {
    # decode_json は「UTF-8のバイト列」を受け取るので、エンコード層を付けずに読む
    open(my $bf, '<:raw', $BASELINE) or die "初期版が読めません: $BASELINE\n";
    local $/; $baseline = decode_json(<$bf>); close $bf;
    print "初期版を読み込みました（" . when($baseline->{captured_at}) . " 時点）\n";
} else {
    make_path('data') unless -d 'data';
    open(my $bf, '>:encoding(UTF-8)', $BASELINE) or die "初期版を書き込めません: $BASELINE\n";
    print $bf JSON::PP->new->canonical->pretty->encode($snapshot);
    close $bf;
    $baseline = $snapshot;
    print(($reset ? "初期版を取り直しました" : "初期版を新規作成しました") . "（" . when($captured) . " 時点）\n");
}

# ---------- ランキングHTML ----------
my $ranks_html = '';
$ranks_html .= render_board($_, $latest{ $_->{key} }, 6) for @BOARDS;

my $base_html = '';
for my $b (@BOARDS) {
    next unless $baseline->{boards}{ $b->{key} };   # 初期版の保存時に無かった部門は出さない
    my $meta = { %$b, kind => $baseline->{kind}{ $b->{key} } // $b->{kind} };
    $base_html .= render_board($meta, $baseline->{boards}{ $b->{key} } // [], 10);
}
my $base_when = when($baseline->{captured_at});

# ---------- サーバー概要（自軍との比較） ----------
print "自軍サーバー（kid=$OUR_KID）を取得中...\n";
my $us = api("/kingdoms/$OUR_KID")->{kingdom};

sub rate {
    my ($kk) = @_;
    return '—' unless $kk->{player_count};
    return sprintf('%.0f%%', 100 * ($kk->{active_7d} // 0) / $kk->{player_count});
}

my @rows = (
    [ '👥 プレイヤー数', fmt($k->{player_count}).'人',  fmt($us->{player_count}).'人',
      $k->{player_count}, $us->{player_count}, 1 ],
    [ '🔥 アクティブ(7日)', fmt($k->{active_7d}).'人（'.rate($k).'）', fmt($us->{active_7d}).'人（'.rate($us).'）',
      $k->{active_7d}, $us->{active_7d}, 1 ],
    [ '🏰 同盟数', fmt($k->{alliance_count}), fmt($us->{alliance_count}), undef, undef, 0 ],
    [ '⚔️ サーバー総戦力', fmt($k->{power}), fmt($us->{power}), $k->{power}, $us->{power}, 1 ],
    [ '📊 平均戦力', fmt($k->{avg_power}), fmt($us->{avg_power}), $k->{avg_power}, $us->{avg_power}, 1 ],
    [ '🗺️ 秘境の試練', fmt($k->{mystic_trial}), fmt($us->{mystic_trial}), $k->{mystic_trial}, $us->{mystic_trial}, 1 ],
    [ '📈 7日の伸び', fmt($k->{power_gain_7d}), fmt($us->{power_gain_7d}), $k->{power_gain_7d}, $us->{power_gain_7d}, 1 ],
    # 順位は小さい方が上位なので、比較用の数値を入れ替えて渡す
    [ '🏅 戦力ランク', '全'.fmt($k->{power_rank}).'位', '全'.fmt($us->{power_rank}).'位',
      $us->{power_rank}, $k->{power_rank}, 1 ],
    [ '🎂 開設日', esc($k->{opened_on}).'<br><span class="sub">'.fmt($k->{age_days}).'日目</span>',
                   esc($us->{opened_on}).'<br><span class="sub">'.fmt($us->{age_days}).'日目</span>', undef, undef, 0 ],
);

my $stats_html = '';
for my $r (@rows) {
    my ($label, $ev, $uv, $en, $un, $cmp) = @$r;
    my ($ec, $uc) = ('', '');
    if ($cmp && defined $en && defined $un) {
        if    ($en > $un) { $ec = ' class="win"' }
        elsif ($un > $en) { $uc = ' class="win"' }
    }
    $stats_html .= qq{                <tr><th>$label</th><td$ec>$ev</td><td$uc>$uv</td></tr>\n};
}

# API側で名前が未登録（null）の場合は「○○サーバー」で代替する
my $kname   = (defined $k->{name}  && $k->{name}  ne '') ? esc($k->{name})  : "${kid}サーバー";
my $us_name = (defined $us->{name} && $us->{name} ne '') ? esc($us->{name}) : "${OUR_KID}サーバー";
my $term_html = $term ? qq{<strong>対戦期間：@{[esc $term]}</strong><br>} : '';
my $latest_when = when($captured);
my $arena_html  = render_arena(fetch_arena());
my $page_when   = strftime('%Y/%m/%d %H:%M', localtime);   # ページを更新した時刻

# ---------- ページ全体 ----------
my $html = <<"PAGE";
<!DOCTYPE html>
<html lang="ja">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <meta name="robots" content="noindex, nofollow">
  <title>$kname（$kid）｜最強王国 敵鯖情報｜CGY 攻略Wiki</title>
  <link rel="stylesheet" href="style.css">
</head>
<body>
  <header class="site-header">
    <a class="brand" href="index.html">
      <span class="logo">🐾</span>
      <span><span class="cgy">CGY</span> 攻略Wiki</span>
    </a>
    <p class="tagline">CritterGangYard 同盟メンバー専用 ／ キングショット攻略まとめ</p>
  </header>

  <nav class="nav">
    <a href="index.html">ホーム</a>
    <a href="basics.html">基本的な情報</a>
    <a href="events.html" class="active">イベント情報</a>
    <a href="heroes.html">英雄育成</a>
    <a href="battle.html">戦闘・編成</a>
  </nav>

  <main>
    <p class="crumb"><a href="event-kingdom.html">← 最強王国 敵鯖情報へ</a></p>

    <section class="hero">
      <h1>🏰 $kname <span class="kid">#$kid</span></h1>
      <p>$term_html
         各項目は見出しをタップで開閉できます。🐾</p>
    </section>

    <section class="card">
      <h2>📋 サーバー概要（自軍との比較）</h2>
      <div class="table-wrap">
        <table class="vs-table">
          <thead>
            <tr>
              <th></th>
              <th class="enemy">$kname<span class="sub">#$kid</span></th>
              <th class="ours">$us_name<span class="sub">#$OUR_KID ぼくら</span></th>
            </tr>
          </thead>
          <tbody>
$stats_html          </tbody>
        </table>
      </div>
      <p class="mini-note">※ 色が付いている方が優勢です。更新日時：$page_when 時点（MightPulse API）</p>
    </section>

    <section class="cat">
      <h2 class="cat-title">📊 ランキング TOP10</h2>
      <p class="cat-lead">各部門の上位10名／10同盟（最新版）です。開戦時のデータは一番下の「初期版」に格納しています。</p>

$ranks_html      <details class="acc">
        <summary>📁 初期版（$base_when 時点）</summary>
        <div class="acc-body">
          <p class="mini-note">開戦時点のランキングです。最新版との比較用に残しています。</p>

$base_html        </div>
      </details>
    </section>

$arena_html  </main>

  <footer class="site-footer">
    <p class="paws">🐾 🐾 🐾</p>
    <p>CGY - CritterGangYard 同盟メンバー専用サイト<br>
       ※このサイトは限定公開です。URLの共有はメンバー内のみでお願いします。</p>
  </footer>
</body>
</html>
PAGE

open(my $fh, '>:encoding(UTF-8)', $out) or die "書き込めません: $out\n";
print $fh $html;
close $fh;

print "\n✅ 生成しました: $out\n";
print "   サーバー : $kname (#$kid)\n";
print "   最新版   : $latest_when 時点\n";
print "   初期版   : $base_when 時点（$BASELINE）\n";
