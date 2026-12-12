#!/usr/bin/perl
use strict;
use warnings;
use utf8;
use lib 'lib';

use Encode qw(decode encode);
use File::Temp qw(tempdir);
use IO::Socket::INET;
use IPC::Open3;
use Symbol qw(gensym);
use Test::More;

my $dir = tempdir( CLEANUP => 1 );
my $config = encode( 'UTF-8', "$dir/站点配置.json" );
open my $config_fh, '>:encoding(UTF-8)', $config or die $!;
print {$config_fh} <<'JSON';
{
  "name": "cli_example",
  "toc_paths": [
    {"xpath": "//section[@id=\"chapters\"]//a"}
  ]
}
JSON
close $config_fh;

my $server = IO::Socket::INET->new(
    LocalAddr => '127.0.0.1',
    LocalPort => 0,
    Listen    => 1,
    ReuseAddr => 1,
) or die "start local HTTP server: $!";
my $port = $server->sockport;

my $server_pid = fork();
die "fork local HTTP server: $!" unless defined $server_pid;
if ( !$server_pid ) {
    alarm 15;
    my $client = $server->accept or exit 1;
    while ( my $line = <$client> ) {
        last if $line =~ /^\r?\n\z/;
    }
    my $html = <<'HTML';
<html><head>
<meta property="og:novel:book_name" content="命令行测试书">
<meta property="og:novel:author" content="测试作者">
</head><body>
<section id="chapters"><a href="1.html">第一章</a></section>
</body></html>
HTML
    my $bytes = Encode::encode( 'UTF-8', $html );
    print {$client} "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=UTF-8\r\nContent-Length: "
        . length( $bytes ) . "\r\nConnection: close\r\n\r\n" . $bytes;
    close $client;
    close $server;
    exit 0;
}
close $server;

my $stderr = gensym;
local $ENV{no_proxy} = '127.0.0.1';
local $ENV{NO_PROXY} = '127.0.0.1';
my $pid = open3(
    undef, my $stdout, $stderr,
    $^X, '-Ilib', 'bin/novel-robot',
    '--json', $config,
    '-u', "http://127.0.0.1:$port/book/",
    '-D',
);
local $/;
my $output = <$stdout> // '';
my $error = <$stderr> // '';
waitpid( $pid, 0 );
my $status = $?;
waitpid( $server_pid, 0 );

is( $status, 0, '--json works through the command-line entry point' )
    or diag decode( 'UTF-8', $error );
my $decoded_output = decode( 'UTF-8', $output );
like( $decoded_output, qr/测试作者,命令行测试书,.*,1/, 'CLI applies a JSON file with a Chinese filename' );

done_testing;
