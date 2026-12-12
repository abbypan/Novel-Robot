#!/usr/bin/perl
use strict;
use warnings;
use utf8;
use lib 'lib';

use Novel::Robot;
use Test::More;

{
    package Local::PagedBrowser;

    sub new {
        my ( $class, $pages ) = @_;
        return bless { pages => $pages, requests => [] }, $class;
    }

    sub request_url {
        my ( $self, $url ) = @_;
        push @{ $self->{requests} }, $url;
        return $self->{pages}{$url} || '';
    }
}

my $first_url  = 'https://example.test/book/';
my $second_url = 'https://example.test/book/p-2.html#dir';
my %pages = (
    $first_url => <<'HTML',
<html><body>
<nav><a href="/">首页</a></nav>
<div id="list" class="dir clear"><ul><li><a href="1.html">第一章</a></li></ul></div>
<a class="gr" href="p-2.html#dir">下一页</a>
</body></html>
HTML
    $second_url => <<'HTML',
<html><body>
<nav><a href="/">首页</a></nav>
<div id="list" class="dir clear"><ul><li><a href="2.html">第二章</a></li></ul></div>
<a class="gr" href="./">下一页</a>
</body></html>
HTML
);

my $robot = Novel::Robot->new( site => 'default' );
my $browser = Local::PagedBrowser->new( \%pages );
$robot->{browser} = $browser;

my $result = $robot->get_novel_items(
    $first_url,
    info_sub      => sub { return {} },
    item_list_sub => $robot->{parser}->can( 'parse_item_list' ),
    next_page_sub => $robot->{parser}->can( 'generate_next_page_url' ),
);

is( scalar @{ $result->{item_list} }, 2, 'merge chapters from two list pages' );
is( $result->{item_list}[1]{title}, '第二章', 'parse chapter from next list page' );
is_deeply(
    $browser->{requests},
    [ $first_url, $second_url ],
    'resolve relative next URL and stop a pagination cycle',
);

my $skip_browser = Local::PagedBrowser->new( \%pages );
$robot->{browser} = $skip_browser;
my $second_page_only = $robot->get_novel_items(
    $first_url,
    info_sub      => sub { return {} },
    item_list_sub => $robot->{parser}->can( 'parse_item_list' ),
    next_page_sub => $robot->{parser}->can( 'generate_next_page_url' ),
    min_page_num  => 2,
    max_page_num  => 2,
);

is_deeply(
    [ map { $_->{title} } @{ $second_page_only->{item_list} } ],
    ['第二章'],
    'fetch skipped pages to discover and select the requested page range',
);

my $info_browser = Local::PagedBrowser->new( \%pages );
$robot->{browser} = $info_browser;
my $info = $robot->get_novel_info( $first_url );
is( $info->{item_num}, 2, 'info-only mode counts all chapters from paged lists by default' );
is_deeply(
    $info_browser->{requests},
    [ $first_url, $second_url ],
    'info-only mode follows the next list page without downloading chapters',
);

my $chapter_html = <<'HTML';
<html><body>
<h1><a href="/book/">测试小说</a> &gt; 第一章</h1>
<div class="con"><p>这是第一段正文，正文容器需要由通用解析器猜测。</p></div>
<div class="prenext"><a href="1-2.html">下一页</a></div>
</body></html>
HTML
my $chapter = $robot->{parser}->parse_novel_item( \$chapter_html );
is( $chapter->{next_url}, '1-2.html', 'keep the next-page URL when chapter content uses the fallback parser' );
like( $chapter->{content}, qr/这是第一段正文/, 'fallback parser still extracts chapter content' );

my $chapter_index = 'https://example.test/book/index.html';
my $chapter_url   = 'https://example.test/book/1.html';
my $chapter_page2 = 'https://example.test/book/1-2.html';
my %chapter_pages = (
    $chapter_index => '<html><body>index</body></html>',
    $chapter_url   => '<div id="content">第一页正文</div><a href="1-2.html">下一页</a>',
    $chapter_page2 => '<div id="content">第二页正文</div><a href="1.html">下一页</a>',
);
my $chapter_browser = Local::PagedBrowser->new( \%chapter_pages );
$robot->{browser} = $chapter_browser;
my $chapter_result = $robot->get_novel_items(
    $chapter_index,
    info_sub      => sub { return {} },
    item_list     => [ { url => '1.html' } ],
    item_list_sub => $robot->{parser}->can( 'parse_item_list' ),
    item_sub      => $robot->{parser}->can( 'parse_novel_item' ),
);
is( scalar @{ $chapter_result->{item_list} }, 1, 'last chapter does not create an empty item' );
like( $chapter_result->{item_list}[0]{content}, qr/第一页正文.*第二页正文/s, 'merge chapter pages' );
is_deeply(
    $chapter_browser->{requests},
    [ $chapter_index, $chapter_url, $chapter_page2 ],
    'stop when chapter pagination cycles to an already visited URL',
);

my $failed_browser = Local::PagedBrowser->new( {
    $chapter_index => '<html><body>index</body></html>',
    $chapter_url   => '<div id="content">已下载正文</div><a href="missing.html">下一页</a>',
} );
$robot->{browser} = $failed_browser;
my $failed_result = $robot->get_novel_items(
    $chapter_index,
    info_sub      => sub { return {} },
    item_list     => [ { url => '1.html' } ],
    item_list_sub => $robot->{parser}->can( 'parse_item_list' ),
    item_sub      => $robot->{parser}->can( 'parse_novel_item' ),
);
is( scalar @{ $failed_result->{item_list} }, 1, 'failed chapter page does not add an empty item' );
like( $failed_result->{item_list}[0]{content}, qr/已下载正文/, 'keep downloaded content when the next page request fails' );

done_testing;
