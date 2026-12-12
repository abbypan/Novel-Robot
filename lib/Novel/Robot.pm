# ABSTRACT: download novel /bbs thread
package Novel::Robot;
use strict;
use warnings;
use utf8;

use Novel::Robot::Parser;
use Novel::Robot::Packer;
use Novel::Robot::Browser;
use Encode::Locale;
use Encode;
use Term::ProgressBar;

our $VERSION = 0.49;

sub new {
	my ( $self, %opt ) = @_;
	$opt{type}            ||= 'html';
	$opt{class}            ||= 'novel';
	#$opt{agent}            ||= 'default';

	my $parser  = Novel::Robot::Parser->new( %opt );
	my $browser = Novel::Robot::Browser->new( %opt );
	my $packer  = Novel::Robot::Packer->new( %opt );

	bless { %opt, parser => $parser, packer => $packer, browser => $browser },
	__PACKAGE__;
}

sub set_parser {
	my ( $self, $site ) = @_;
	$self->{site}   = $site;
	$self->{parser} = Novel::Robot::Parser->new( %$self, site => $site );
	return $self;
}

sub set_packer {
	my ( $self, $type ) = @_;
	$self->{type}   = $type;
	$self->{packer} = Novel::Robot::Packer->new( %$self );
	return $self;
}

sub get_novel_info {
	my ( $self, $url, %o ) = @_;
	my $r = $self->_fetch_toc( $url, %o );
	( $r->{toc}, $r->{item_num} ) = $self->{parser}->normalize_toc( $r->{toc}, $url );

	return $r;
}

sub get_novel {
	my ( $self, $index_url, %o ) = @_;


	#class: novel, tiezi, page
	my $class = $self->{class} || 'novel';
	my  $novel_ref = $self->can("get_${class}_ref")->( $self, $index_url, %o );
	return unless ( $novel_ref );

	my $toc = $novel_ref->{toc};
	return unless ( ref($toc) eq 'ARRAY' and @$toc );

	while ( @$toc and ! $toc->[-1]{content} ) {
		pop @$toc;
	}

	return unless ( @$toc );

	my $last_item_num = $novel_ref->{toc}[-1]{id} ||  $novel_ref->{item_num} || scalar( @{ $novel_ref->{toc} } ) ;

	my $dst_f = $self->{packer}->main( $novel_ref, \%o );
	my $dst_fname = decode(locale=>$dst_f);
	print "info: $novel_ref->{writer}-$novel_ref->{book}-$last_item_num\noutput: $dst_fname\nlast_item_num: $last_item_num\n" if ( $o{verbose} );

	return wantarray ? ( $dst_f, $novel_ref ) : $dst_f;
} ## end sub get_novel

sub get_novel_ref {
	my ( $self, $index_url, %o ) = @_;

	#return $self->get_tiezi_ref( $index_url, %o ) if ( $self->{parser}->class() eq 'tiezi' );

	my ( $r, $toc, $max_item_num );

	if ( $index_url !~ /^https?:/ ) {
		#parse txt
		$r = $self->{parser}->parse_novel( $index_url, %o );
	} else {


		$r = $self->_fetch_toc( $index_url, %o );
		$self->_download_toc( $index_url, $r, %o );

		#$r->{item_num}  = $max_item_num || undef;

	} ## end else [ if ( $index_url !~ /^https?:/)]

	( $r->{toc}, $r->{item_num} ) = $self->{parser}->normalize_toc( $r->{toc}, $index_url );
	$self->{parser}->filter_toc( $r, %o );

	for my $k ( qw/writer book/ ) {
		$r->{$k} = $o{$k} if ( exists $o{$k} );
		$r->{$k} = $self->{parser}->tidy_string( $r->{$k} );
	}

	return $r;
} ## end sub get_novel_ref

sub _build_hooks {
	my ( $self, $overrides ) = @_;
	my $parser = $self->{parser};
	return {
		prepare_novel_request => $parser->can( 'prepare_novel_request' ),
		parse_novel           => $parser->can( 'parse_novel' ),
		parse_toc_page        => $parser->can( 'parse_toc_page' ),
		parse_toc_page_urls   => $parser->can( 'parse_toc_page_urls' ),
		find_next_toc_page    => $parser->can( 'find_next_toc_page' ),
		parse_item_page       => $parser->can( 'parse_item_page' ),
		find_next_item_page   => $parser->can( 'find_next_item_page' ),
		%{ $self->{hooks} || {} },
		%{ $overrides || {} },
	};
}

sub _fetch_toc {
	my ( $self, $url, %o ) = @_;
	my $hooks = $self->_build_hooks( $o{hooks} );

	if ( $hooks->{prepare_novel_request} ) {
		($url, $o{post_data}) = $hooks->{prepare_novel_request}->( $self->{parser}, $url, $o{post_data} );
	}

	my $html = $self->{browser}->request_url( $url, $o{post_data} );
	my $current_page_url = $url;

	my $info = $hooks->{parse_novel}->( $self->{parser}, \$html ) || {};
	my $toc_is_complete = defined $o{toc} || ref $info->{toc} eq 'ARRAY';
	my $toc = $o{toc} || $info->{toc}
		|| $hooks->{parse_toc_page}->( $self->{parser}, \$html ) || [];

	my $i = 1;
	unless ( $hooks->{stop} and $hooks->{stop}->( $self->{parser}, $info, $toc, $i, %o ) or $toc_is_complete ) {
		$toc = [] if ( $o{min_toc_page_num} and $o{min_toc_page_num} > 1 );
		my $page_list = $hooks->{parse_toc_page_urls}
			? $hooks->{parse_toc_page_urls}->( $self->{parser}, \$html, { url => $url, page_num => 1, novel => $info } )
			: undef;
		my %seen_page = ( $current_page_url => 1 );
		while ( 1 ) {
			$i++;
			my $u =
			$page_list ?  $page_list->[ $i - 2 ] :
			( $hooks->{find_next_toc_page} ? $hooks->{find_next_toc_page}->(
				$self->{parser}, \$html,
				{ url => $current_page_url, page_num => $i - 1, novel => $info },
			) : undef );
			last unless ( $u );
			last if ( $o{max_toc_page_num} and $i > $o{max_toc_page_num} );


			my ( $u_url, $u_post_data ) = ref( $u ) eq 'HASH' ? @{$u}{qw/url post_data/} : ( $u, undef );
			$u_url = $self->{parser}->generate_abs_url( $u_url, $current_page_url );
			last if ( !$u_url or $seen_page{$u_url}++ );
			my $c = $self->{browser}->request_url( $u_url, $u_post_data );
			last unless ( $c );
			$current_page_url = $u_url;
			$html = $c;
			next if ( $o{min_toc_page_num} and $i < $o{min_toc_page_num} );
			my $fs = $hooks->{parse_toc_page}->( $self->{parser}, \$c );
			last unless ( $fs );

			push @$toc, @$fs;
			last if ( $hooks->{stop} and $hooks->{stop}->( $self->{parser}, $info, $toc, $i, %o ) );
		}
	} ## end unless a stop hook ends toc pagination

	#lofter倒序
	if ( $o{reverse_toc} ){
		$toc = [ reverse @$toc ];
		my $max_id = $toc->[0]{id};
		if($max_id){
			$_->{id} = $max_id - $_->{id} +1 for(@$toc);
		}
	}
	$info->{item_num} = ( $#$toc >= 0 and exists $toc->[-1]{id} ) ? $toc->[-1]{id} : ( scalar( @$toc ) || $i );

	$info->{url} = $url;
	$info->{toc} = $toc || [];
	$info->{writer_url} = $self->{parser}->generate_abs_url( $info->{writer_url}, $url );
	return $info;
} ## end sub _fetch_toc

sub _download_toc {
	my ( $self, $url, $info, %o ) = @_;
	my $hooks = $self->_build_hooks( $o{hooks} );
	( $info->{toc}, $info->{item_num} ) = $self->{parser}->normalize_toc( $info->{toc} || [], $url );
	my $toc = $info->{toc} || [];
	if ( $hooks->{parse_item_page} ) {
		my @download_indexes = grep {
			my $id = $toc->[$_]{id} // ( $_ + 1 );
			$self->{parser}->is_item_in_range( $id, $o{min_item_num}, $o{max_item_num} )
				and ( !exists $o{back_index} or $_ + $o{back_index} <= $#$toc );
		} ( 0 .. $#$toc );
		my $download_total = scalar @download_indexes;
		my $progress_done = 0;
		my $progress;
		if ( $o{progress} ) {
			my $writer = $info->{writer} // '';
			my $book = $info->{book} // $info->{title} // '';
			print "writer: $writer\nbook: $book\nnum: $download_total\n";
			$progress = Term::ProgressBar->new( { count => $download_total } )
				if ( $download_total );
		}

		for my $i ( 0 .. $#$toc ) {
			my $r = $toc->[$i];
			$r->{id} //= $i + 1;

			#$r->{url} = URI->new_abs( $r->{url}, $url )->as_string;
			$r->{url} = $self->{parser}->generate_abs_url( $r->{url}, $url );

			next unless ( $self->{parser}->is_item_in_range( $r->{id}, $o{min_item_num}, $o{max_item_num} ) );
			if(exists $o{back_index}){
				last if($i + $o{back_index} > $#$toc);
			}

			$self->_fetch_item( $url, $r, $i < $#$toc ? $toc->[ $i + 1 ] : undef, $hooks, %o );

			$progress->update( ++$progress_done ) if ( $progress );
		}

	}

	print "\n\n" if ( $o{progress} );
	return $info;
}

sub _fetch_item {
	my ( $self, $novel_url, $item, $next_item, $hooks, %o ) = @_;
	my $page_num = 1;
	if ( $item->{url} ) {
		my $c = $self->{browser}->request_url( $item->{url}, $item->{post_data} );
		return $item unless ( defined $c and length $c );
		my $item_page = $hooks->{parse_item_page}->( $self->{parser}, \$c );
		$item->{content} = $item_page->{content} if $item_page && !length( $item->{content} // '' );
		$item->{$_} //= $item_page->{$_} for keys %{ $item_page || {} };
		$item->{next_url} = $hooks->{find_next_item_page}->(
			$self->{parser}, \$c, $item_page,
			{ url => $item->{url}, page_num => $page_num, item => $item },
		) if $hooks->{find_next_item_page};
	} else {
		my $item_page = $hooks->{parse_item_page}->( $self->{parser}, $item );
		$item->{content} = $item_page->{content} if $item_page && !length( $item->{content} // '' );
		$item->{$_} //= $item_page->{$_} for keys %{ $item_page || {} };
	}

	my $next_item_url = $next_item && $next_item->{url}
		? $self->{parser}->generate_abs_url( $next_item->{url}, $novel_url ) : undef;
	my $current_url = $item->{url};
	my %seen = ( $current_url => 1 );
	while ( $item->{next_url} ) {
		my $url = $self->{parser}->generate_abs_url( $item->{next_url}, $current_url || $novel_url );
		last unless $url;
		last if ( defined $next_item_url and $url eq $next_item_url );
		last if $seen{$url}++;
		my $c = $self->{browser}->request_url( $url, $item->{post_data} );
		last unless ( defined $c and length $c );
		$current_url = $url;
		$page_num++;
		my $item_page = $hooks->{parse_item_page}->( $self->{parser}, \$c );
		last unless ref $item_page eq 'HASH';
		$item->{content} .= "\n\n" . $item_page->{content}
			if defined $item_page->{content} && length $item_page->{content};
		$item->{next_url} = $hooks->{find_next_item_page}
			? $hooks->{find_next_item_page}->(
				$self->{parser}, \$c, $item_page,
				{ url => $url, page_num => $page_num, item => $item },
			)
			: $item_page->{next_url};
		last unless defined $item->{next_url} && length $item->{next_url};
	}
	return $item;
}

sub get_tiezi_ref {
	my ( $self, $url, %o ) = @_;

	my $topic = $self->_fetch_toc(
		$url,
		hooks => {
			parse_toc_page      => $self->{parser}->can( 'parse_item_page' ),
			parse_toc_page_urls => $self->{parser}->can( 'parse_toc_page_urls' ),
			stop => sub {
				my ( $parser, $info, $toc ) = @_;
				return $parser->is_list_overflow( $toc, $o{max_item_num} );
			},
		},
		%o,
	);

	$topic->{toc} = $self->{parser}->normalize_toc( $topic->{toc}, $url );

	unshift @{$topic->{toc}}, $topic if ( $topic->{content} );
	my %r = (
		%$topic,
		url       => $url,
		writer => $o{writer} || $topic->{writer},
		book   => $o{book}   || $topic->{book} || $topic->{title},
	);
	$self->{parser}->filter_toc( \%r, %o );

	return \%r;
} ## end sub get_tiezi_ref

sub get_page_ref {
	my ( $self, $url, %o ) = @_;

	my ( $c ) = $self->{browser}->request_url($url);
	my $r = $self->{parser}->parse_item_page( \$c );

	my $page= {
		writer => $o{writer},
		book => $o{book},
		url => $url,
		toc => [ $r ],
	};

	return $page;
}

sub get_board_ref {
	my ( $self, $board_url, %o ) = @_;

	my $html = $self->{browser}->request_url( $board_url );
	return unless ( $html );

	my $info = $self->{parser}->parse_board( \$html ) || {};
	my @items;
	push @items, @{ $self->{parser}->parse_board_item( \$html ) || [] }
		unless ( $o{min_toc_page_num} and $o{min_toc_page_num} > 1 );

	if ( my $parse_board_list = $self->{parser}->can( "parse_board_list" ) ) {
		my $page_urls = $parse_board_list->( $self->{parser}, \$html ) || [];
		my $page_num = 1;
		for my $page_url ( @$page_urls ) {
			$page_num++;
			next if ( $o{min_toc_page_num} and $page_num < $o{min_toc_page_num} );
			last if ( $o{max_toc_page_num} and $page_num > $o{max_toc_page_num} );

			my $page_html = $self->{browser}->request_url( $page_url );
			last unless ( $page_html );
			push @items, @{ $self->{parser}->parse_board_item( \$page_html ) || [] };
			last if ( $self->{parser}->is_list_overflow( \@items, $o{max_item_num} ) );
		}
	}

	my ( $toc, $item_num ) = $self->{parser}->normalize_toc( \@items, $board_url );
	$toc = [ grep {
		$self->{parser}->is_item_in_range( $_->{id}, $o{min_item_num}, $o{max_item_num} )
	} @$toc ];
	$_->{writer} //= $info->{writer} for @$toc;

	return {
		%$info,
		url       => $board_url,
		item_num  => $item_num,
		toc => $toc,
	};
}


#sub extract_elements {
#    my ( $self, $h, %o ) = @_;
#    $o{path} ||= {};
#
#    my $r = {};
#    while ( my ( $xk, $xr ) = each %{ $o{path} } ) {
#        $r->{$xk} = $self->scrape_element( $h, $xr );
#    }
#    $r = $o{sub}->( $self, $h, $r ) if ( $o{sub} );
#    return $r;
#}

1;
