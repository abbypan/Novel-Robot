#!/usr/bin/perl
use strict;
use warnings;
use utf8;
use lib 'lib';

use File::Temp qw(tempdir);
use Novel::Robot;
use Novel::Robot::Parser;
use Test::More;

my $dir = tempdir( CLEANUP => 1 );
my $config = "$dir/example.json";
open my $fh, '>:encoding(UTF-8)', $config or die $!;
print {$fh} <<'JSON';
{
  "name": "example",
  "domains": ["novel.example.test"],
  "toc_paths": [
    {"xpath": "//section[@id=\"chapters\"]//a"}
  ],
  "item_content_paths": [
    {"xpath": "//main", "extract": "HTML"}
  ]
}
JSON
close $fh;

my $parser = Novel::Robot::Parser->new(
    site            => 'https://novel.example.test/book/',
    site_config_dir => $dir,
);
is( ref $parser, 'Novel::Robot::Parser', 'JSON-only site uses the generic parser' );
is( $parser->{site}, 'example', 'detect site from domains declared in JSON' );

my $toc_html = '<section id="chapters"><a href="1.html">第一章</a></section>';
my $toc = $parser->parse_toc_page( \$toc_html );
is( $toc->[0]{title}, '第一章', 'use toc path from site JSON' );

my $item_html = '<main><p>配置正文</p></main>';
my $item_page = $parser->parse_item_page( \$item_html );
like( $item_page->{content}, qr/配置正文/, 'use item content path from site JSON' );

my $empty_html = '<html><body><p>没有链接</p></body></html>';
ok( !defined scalar $parser->parse_toc_page( \$empty_html ), 'generic toc guessing handles pages without links' );

my $explicit = Novel::Robot::Parser->new(
    site => 'https://unmatched.example.test/book/',
    json => $config,
);
is( ref $explicit, 'Novel::Robot::Parser', 'explicit JSON can use the generic parser' );
is( $explicit->{site}, 'example', 'explicit JSON selects its named site without domain matching' );
my $explicit_toc = $explicit->parse_toc_page( \$toc_html );
is( $explicit_toc->[0]{title}, '第一章', 'explicit JSON rules are applied' );

my $unknown = Novel::Robot::Parser->new(
    site            => 'https://unknown.example.test/book/',
    site_config_dir => $dir,
);
is( ref $unknown, 'Novel::Robot::Parser', 'unknown site uses the generic parser' );
is( $unknown->{site}, 'default', 'unknown domain falls back to default' );

my $subclass = Novel::Robot::Parser->new(
    site            => 'jjwxc',
    site_config_dir => $dir,
);
isa_ok( $subclass, 'Novel::Robot::Parser::jjwxc', 'explicit site can load a subclass without JSON' );

my $robot = Novel::Robot->new( site => 'default', site_config_dir => $dir );
$robot->set_parser( 'jjwxc' );
isa_ok( $robot->{parser}, 'Novel::Robot::Parser::jjwxc', 'set_parser delegates site selection to the parser constructor' );

eval { Novel::Robot::Parser->new( json => "$dir/missing.json" ) };
like( $@, qr/site JSON config does not exist/, 'missing explicit JSON has a clear error' );

my $invalid = "$dir/invalid.json";
open my $invalid_fh, '>:raw', $invalid or die $!;
print {$invalid_fh} '{ invalid JSON';
close $invalid_fh;
eval { Novel::Robot::Parser->new( json => $invalid ) };
like( $@, qr/invalid site config/, 'invalid explicit JSON has a clear error' );

my $invalid_name = "$dir/invalid-name.json";
open my $invalid_name_fh, '>:raw', $invalid_name or die $!;
print {$invalid_name_fh} '{"name":"../unsafe"}';
close $invalid_name_fh;
eval { Novel::Robot::Parser->new( json => $invalid_name ) };
like( $@, qr/invalid name/, 'unsafe parser names are rejected' );

my $invalid_rules = "$dir/invalid-rules.json";
open my $invalid_rules_fh, '>:raw', $invalid_rules or die $!;
print {$invalid_rules_fh} '{"name":"broken","toc_paths":{}}';
close $invalid_rules_fh;
eval { Novel::Robot::Parser->new( json => $invalid_rules ) };
like( $@, qr/toc_paths must be an array/, 'invalid rule collections are rejected while loading JSON' );

my $priority = Novel::Robot::Parser->new(
    json => $config,
    book_path => '//h2', writer_path => '//address', content_path => '//article',
    toc_path => '//nav//a',
);
$priority->{config}{book_paths} = [ { xpath => '//h1' } ];
$priority->{config}{writer_paths} = [ { xpath => '//aside' } ];
my $priority_html = '<h1>JSON书名</h1><h2>指定书名</h2><aside>JSON作者</aside><address>指定作者</address><main>JSON正文</main><article>指定正文</article><nav><a href="2.html">指定目录</a></nav><section id="chapters"><a href="1.html">JSON目录</a></section>';
my $priority_info = $priority->parse_novel( \$priority_html );
is( $priority_info->{book}, '指定书名', 'explicit book path takes precedence over JSON' );
is( $priority_info->{writer}, '指定作者', 'explicit writer path takes precedence over JSON' );
like( $priority->parse_item_page( \$priority_html )->{content}, qr/指定正文/, 'explicit content path takes precedence over JSON' );
is( $priority->parse_toc_page( \$priority_html )->[0]{title}, '指定目录', 'explicit toc path takes precedence over JSON' );

done_testing;
