use strict;
use warnings;
use lib 'lib';
use File::Temp qw(tempdir);
use Test::More;

our ( @command, $exit_status );
BEGIN {
    *CORE::GLOBAL::system = sub {
        @command = @_;
        return $exit_status if $exit_status;
        open my $fh, '>', $command[2] or die $!;
        print {$fh} 'converted';
        close $fh;
        return 0;
    };
}
use Novel::Robot::Packer;

my $dir = tempdir( CLEANUP => 1 );
my $input = "$dir/input with spaces.html";
open my $fh, '>', $input or die $!;
print {$fh} '<p>content</p>';
close $fh;
my $output = "$dir/output with spaces.epub";
my $writer = 'author "quoted" $(literal)';
my $packer = Novel::Robot::Packer->new;
is( $packer->convert_novel( $input, $output, { type => 'epub', writer => $writer } ), $output, 'return the successfully converted file' );
is_deeply( [ @command[0..2] ], [ 'ebook-convert', $input, $output ], 'pass filenames as individual arguments' );
my %args = @command[3 .. $#command - 1];
is( $args{'--authors'}, $writer, 'preserve shell metacharacters in metadata literally' );
is( $command[-1], '--dont-split-on-page-breaks', 'enable EPUB option based on output format' );

$exit_status = 7 << 8;
eval { $packer->convert_novel( $input, $output, { type => 'epub' } ) };
like( $@, qr/failed with exit code 7/, 'report converter failure even if an older output exists' );
eval { $packer->main( { writer => 'a', book => 'b', toc => [] }, { type => 'epub', output => $output } ) };
like( $@, qr/failed with exit code 7/, 'main propagates conversion failure' );
done_testing;
