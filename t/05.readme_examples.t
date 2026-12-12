#!/usr/bin/perl
use strict;
use warnings;
use utf8;

use FindBin;
use File::Spec;
use Test::More;

my $root = File::Spec->catdir( $FindBin::RealBin, '..' );
my $readme = File::Spec->catfile( $root, 'README.pod' );

open my $fh, '<:encoding(UTF-8)', $readme or die "open $readme: $!";

my @tests;
my %section_tests = (
    EXAMPLE => [qw(t/01.get_novel_info.t t/02.parser_txt.t t/03.packer.t)],
    'site json' => [qw(t/09.site_config.t t/10.cli_json.t)],
    'download novel' => ['t/01.get_novel_info.t'],
    'parse txt' => [qw(t/02.parser_txt.t t/03.packer.t)],
    'only print info' => ['t/01.get_novel_info.t'],
    'convert ebook' => ['t/03.packer.t'],
    'bulk download' => ['t/04.board_jjwxc.t'],
    get_novel => ['t/01.get_novel_info.t'],
    get_novel_ref => ['t/02.parser_txt.t'],
    get_novel_info => ['t/01.get_novel_info.t'],
);
my $heading = '';
my $line_num = 0;
my $example_count = 0;

while ( my $line = <$fh> ) {
    $line_num++;

    if ( $line =~ /^=head\d\s+(.+)/ ) {
        $heading = $1;
        @tests = @{ $section_tests{$heading} || [] };
        for my $test ( @tests ) {
            my $path = File::Spec->catfile( $root, $test );
            ok( -f $path, "$test exists for README section '$heading'" );
            like( $test, qr{^t/.+\.t$}, "$test is a .t test" );
        }
        next;
    }

    next unless $line =~ /^\s+(?:novel-robot\b|my \$xs\b|my \$r\s*=\s*\$xs->|\$xs->get_novel\b)/;
    $example_count++;
    ok( @tests, "README example at line $line_num has a corresponding .t test" );
}

ok( $example_count > 0, 'README contains checked examples' );
done_testing;
