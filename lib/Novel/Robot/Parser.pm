# ABSTRACT: get novel / bbs content from website
package  Novel::Robot::Parser;

use strict;
use warnings;
use utf8;

use Encode;
use File::Basename qw(dirname);
use File::Spec;
use HTML::TreeBuilder;
use JSON;
use URI;
use Web::Scraper;


our %SITE_CONFIG_CACHE;

our @CONFIG_RULE_FIELDS = qw(
	book_paths writer_paths toc_paths item_content_paths item_title_paths
	next_toc_page_paths next_item_page_paths
);

our %NULL_INDEX = (
	url        => '',
	book       => '',
	writer     => '',
	writer_url => '',
	toc  => [],

	intro    => '',
	series   => '',
	progress => '',
	word_num => '',
);

our %NULL_CHAPTER = (
	content    => '',
	id         => 0,
	pid        => 0,
	time       => '',
	title      => '',
	url        => '',
	writer     => '',
	writer_say => '',
	abstract   => '',
	word_num   => '',
	type       => '',
);


sub new {
	my ( $class, %opt ) = @_;
	my $config_dir = $opt{site_config_dir} || $ENV{NOVEL_ROBOT_SITE_CONFIG_DIR}
		|| File::Spec->catdir( dirname(__FILE__), 'sites' );
	my $configs = $class->_load_site_configs( $config_dir );
	my $explicit_config = $opt{json}
		? $class->_load_site_config_file( $opt{json} )
		: undef;
	my $site = $explicit_config ? $explicit_config->{name} : undef;
	$site ||= $class->detect_site( $opt{site}, $configs );
	my $config = {
		%{ $class->default_config },
		%{ $explicit_config || $configs->{sites}{$site} || {} },
	};
	my $parser_class = $class->_load_site_parser( $site );
	return bless {
		%opt,
		site            => $site,
		config          => $config,
		site_config     => $opt{json},
		site_config_dir => $config_dir,
	}, $parser_class;
}

sub default_config { return {} }

sub _load_site_config_file {
	my ( $class, $file ) = @_;
	die "site JSON config does not exist: $file" unless ( defined $file and -f $file );
	open my $fh, '<:raw', $file or die "open site config $file: $!";
	local $/;
	my $config = eval { JSON->new->utf8->decode( <$fh> ) };
	die "invalid site config $file: $@" if ( !$config || ref $config ne 'HASH' );
	die "site config $file has no name" unless $config->{name};
	$class->_validate_site_config( $config, $file );
	return $config;
}

sub _validate_site_config {
	my ( $class, $config, $file ) = @_;
	my $name = $config->{name};
	die "site config $file: invalid name '$name'"
		unless !ref( $name ) && $name =~ /\A[A-Za-z][A-Za-z0-9_]*\z/;

	if ( exists $config->{domains} ) {
		die "site config $file: domains must be an array"
			unless ref( $config->{domains} ) eq 'ARRAY';
		for my $i ( 0 .. $#{ $config->{domains} } ) {
			my $domain = $config->{domains}[$i];
			die "site config $file: domains[$i] must be a non-empty string"
				if ref( $domain ) || !defined( $domain ) || $domain !~ /\S/;
		}
	}

	for my $field ( @CONFIG_RULE_FIELDS ) {
		next unless exists $config->{$field};
		die "site config $file: $field must be an array"
			unless ref( $config->{$field} ) eq 'ARRAY';
		for my $i ( 0 .. $#{ $config->{$field} } ) {
			my $rule = $config->{$field}[$i];
			die "site config $file: $field\[$i] must be an object"
				unless ref( $rule ) eq 'HASH';
			die "site config $file: $field\[$i] requires xpath or regex"
				unless ( defined $rule->{xpath} && !ref( $rule->{xpath} ) && $rule->{xpath} =~ /\S/ )
					|| ( defined $rule->{regex} && !ref( $rule->{regex} ) && $rule->{regex} =~ /\S/ );
			die "site config $file: $field\[$i].extract must be a string"
				if exists $rule->{extract} && ref( $rule->{extract} );
		}
	}
	return $config;
}

sub _load_site_configs {
	my ( $class, $config_dir ) = @_;
	return $SITE_CONFIG_CACHE{$config_dir} if $SITE_CONFIG_CACHE{$config_dir};

	my ( %sites, %domains );
	my @files;
	if ( -d $config_dir ) {
		opendir my $dh, $config_dir or die "open site config directory $config_dir: $!";
		@files = map { File::Spec->catfile( $config_dir, $_ ) }
			sort grep { /\.json\z/ && -f File::Spec->catfile( $config_dir, $_ ) } readdir $dh;
		closedir $dh;
	}
	for my $file ( @files ) {
		my $config = $class->_load_site_config_file( $file );
		my $name = $config->{name};
		die "duplicate site config: $name" if exists $sites{$name};
		$sites{$name} = $config;
		for my $domain ( @{ $config->{domains} || [] } ) {
			$domain = lc $domain;
			die "duplicate site domain: $domain" if exists $domains{$domain};
			$domains{$domain} = $name;
		}
	}
	return $SITE_CONFIG_CACHE{$config_dir} = { dir => $config_dir, sites => \%sites, domains => \%domains };
}

sub _load_site_parser {
	my ( $class, $site ) = @_;
	return $class if ( !$site || $site eq 'default' );
	die "invalid site parser name: $site"
		unless $site =~ /\A[A-Za-z][A-Za-z0-9_]*\z/;
	my $module = "Novel::Robot::Parser::$site";
	(my $file = "$module.pm") =~ s{::}{/}g;
	my $loaded = eval { require $file; 1 };
	return $module if $loaded;
	return $class if $@ =~ /Can't locate \Q$file\E/;
	die $@;
}

sub domain { }

sub detect_domain {
	my ( $self, $url ) = @_;
	return ( $url, $url ) unless ( $url =~ /^https?:/ );

	my ( $dom ) = $url =~ m#^.*?\/\/(.+?)(?:/|$)#;

	my $base_dom = $dom;
	$base_dom =~ s/^[^.]+\.//;
	$base_dom = $base_dom =~ /\./ ? $base_dom : $dom;
	return ( $dom, $base_dom );
}

sub detect_site {
	my ( $self, $s, $configs ) = @_;

	if ( $s and $s =~ /^https?:/ ) {
		my $dom = lc( URI->new($s)->host || '' );
		return $configs->{domains}{$dom} if ( $configs && exists $configs->{domains}{$dom} );
		return 'default';
	}

	if($s and -f $s){
		my ( $suffix ) = $s =~ m#\.([^.]+)$#;
		return 'txt' if(lc($suffix) eq 'txt');
		return 'default';
	}

	return $s || 'default';
}

sub _config_rules {
	my ( $self, $name ) = @_;
	return map {
		my %rule = %$_;
		$rule{path} = delete $rule{xpath} if exists $rule{xpath};
		\%rule;
	} @{ $self->{config}{$name} || [] };
}

sub class { 'novel' }
sub charset   { 'cp936' }
sub base_url  { }

sub prepare_novel_request {
	my ( $self, $index_url, @args ) = @_;
	return ( $index_url, @args );
}

sub find_next_toc_page {
	my ( $self, $h, $context ) = @_;
	return unless ( $h and $$h );

	my $next_url = $self->scrape_element(
		$h,
		[
			$self->_config_rules( 'next_toc_page_paths' ),
			{ path => '//a[normalize-space(.)="下一页"]', extract => '@href' },
			{ path => '//a[contains(@class,"next")]', extract => '@href' },
		],
	);
	return unless ( defined $next_url and $next_url =~ /\S/ );

	return $self->generate_abs_url( $next_url, $context->{url} );
}

sub parse_toc_page_urls { return }

sub find_next_item_page {
	my ( $self, $h, $item_page, $context ) = @_;
	return $item_page->{next_url};
}

sub parse_novel {
	my ( $self, $h, %o ) = @_;

	my $r = {};

	$r->{book} ||= $self->scrape_element(
		$h,
		[
			{ path => $self->{book_path} },
			{ regex => $self->{book_regex} },
			$self->_config_rules( 'book_paths' ),
			{ path  => '//meta[@name="og:novel:book_name"]',     extract => '@content' },
			{ path  => '//meta[@property="og:novel:book_name"]', extract => '@content' },
			{ path  => '//meta[@property="og:title"]',           extract => '@content' },
			{ path  => '//div[@id="title"]', },
			{ regex => qr#<title>[^<]+?([^,<]+?)全文阅读,#si, },
			{ regex => qr#<title>[^<]*?《([^,<]+?)》#si, },
			{ regex => qr#<title>[^<]+?,([^,<]+?)最新章节#si, },
			{ path  => '//div[@class="title"]', },
			{ path=> '//div[@class="mytitle"]' },
			{ path  => '//h1//a', },
			{ path  => '//h1', },
			{ path  => '//h2//a', },
			{ path  => '//h2', },
		],
		#sub => $self->can( "tidy_writer_book" ),
	);

	$r->{writer} ||= $self->scrape_element(
		$h,
		[
			{ path => $self->{writer_path} },
			{ regex => $self->{writer_regex} },
			$self->_config_rules( 'writer_paths' ),
			{ path => '//meta[@name="author"]', extract => '@content' },
			{ path => '//meta[@name="Author"]', extract => '@content' },
			{ path  => '//meta[@name="og:novel:author"]',     extract => '@content' },
			{ path  => '//meta[@property="og:novel:author"]', extract => '@content' },
			{ path  => '//*[@class="author"]', },
			{ path  => '//*[@class="writer"]', },
			{ regex => qr#<span>作者：</span>([^<]+)#si, },
			{ regex => qr#作者：<span>([^<]+)</span>#si, },
			{ regex => qr#<(?:em|i|h3|h2|span)>作者：([^<]+)</(?:em|i|h3|h2|span)>#si, },
			{ regex => qr#作者：(?:<span>)?<a[^>]*>([^<]+)</a>#si, },
			{ regex => qr#<p>作(?:&nbsp;|\s)*者：([^<]+)</p>#si, },
			{ regex => qr#作者：([^<]+?) 发布时间：#s, },
			{ regex => qr#content="([^"]+?)最新著作#s, },
			{ regex => qr#<title>[^<,]+?最新章节\(([^<,]+?)\),#si, },
			{ regex => qr#<title>[^<,]+?作者：([^<,]+?)_#si, },
			{ regex => qr#content="[^"]+?,([^",]+?)作品#s, },
			{ regex => qr#>作者：([^<,]+?)<#si, },
		],
		#sub => $self->can( "tidy_writer_book" ),
	);

	$r->{$_} = $self->tidy_writer_book( $r->{$_} ) for qw/writer book title/;

	return $r;
} ## end sub parse_novel


sub _parse_toc_page_by_path {
	my ( $self, $h ) = @_;
	return unless($h and $$h);

	my $path_list = [
		$self->{toc_path},
		map( { $_->{path} } $self->_config_rules( 'toc_paths' ) ),
		'//div[@id="list"]//a',
		'//dl[@class="chapterlist"]//dd//a',
	];

	for my $pr (@$path_list){
		next unless($pr);

		my $s = scraper {
			process $pr,
			'toc[]' => {
				'title' => 'TEXT',
				'url'   => '@href'
			};
		};
		my $ref = $s->scrape( $h );

		return $ref->{toc} if($ref->{toc});
	}
	return ;
}

sub _guess_toc_page {
	my ( $self, $h ) = @_;

	my $new_h = $$h;
	$new_h=~s#<dt>[^<]+最新\d+章节</dt>.+?<dt>#<dt>#s;

	my $tree = HTML::TreeBuilder->new();
	$tree->parse( $new_h );

	my @links = $tree->look_down( '_tag', 'a' );
	@links = grep { $_->attr( 'href' ) } @links;
	return [] unless @links;
	for my $x ( @links ) {
		my $up_url = $x->attr( 'href' );
		$up_url =~ s#/[^/]+/?$#/#;
		$up_url = '.' if ( $up_url !~ m#/# );

		$x = { parent => $up_url, depth => $x->depth(), url => $x->attr( 'href' ), title => $x->as_text() };
	}

	my @out_links;
	my @temp_arr = ( $links[0] );
	my $parent   = $links[0]{parent};
	my $depth    = $links[0]{depth};
	for ( my $i = 1 ; $i <= $#links ; $i++ ) {
		if ( $depth == $links[$i]{depth} and $parent eq $links[$i]{parent} ) {
			push @temp_arr, $links[$i];
		} else {
			push @out_links, [@temp_arr];
			@temp_arr = ( $links[$i] );
			$depth    = $links[$i]{depth};
			$parent   = $links[$i]{parent};
		}
	}

	push @out_links, \@temp_arr if ( @temp_arr );

	@out_links = sort { scalar( @$b ) <=> scalar( @$a ) } @out_links;

	my $res_arr;
	my $title_regex =
	qr/引子|楔子|内容简介|正文|序言|文案|第\s*[０１２３４５６７８９零○〇一二三四五六七八九十百千\d]+\s*(章|节)|(^[0-9]+)/;
	my $chap_num_regex = qr/(^|\/)\d+(\.html)?$/;
	for my $arr ( @out_links ) {
		my $x = $arr->[0];
		my $y = $arr->[1];
		my $z = $arr->[-1];

		$res_arr = $arr if ( $self->{chapter_url_regex}   and $x->{url}   =~ /$self->{chapter_url_regex}/ );
		$res_arr = $arr if ( $self->{chapter_title_regex} and $x->{title} =~ /$self->{chapter_title_regex}/ );
		$res_arr = $arr
		if ( ($x and $x->{title} =~ /$title_regex/) or ( $y and $y->{title} =~ /$title_regex/ ) or ( $z and $z->{title} =~ /$title_regex/ ) );
		$res_arr = $arr if ( ( $x->{url} =~ /$chap_num_regex/ or $z->{url} =~ /$chap_num_regex/ ) and scalar( @$arr ) > 50 );

		#$res_arr= $arr if( ($x->{url}=~/\/?\d+$/ or $z->{url}=~/\/?\d+$/) and scalar(@$arr)>50);
		last if ( $res_arr );
	}
	return [] unless $res_arr && @$res_arr;

	#remove not chapter url
	while ( 1 ) {
		my $x = $res_arr->[0];
		my $y = $res_arr->[ int( $#$res_arr / 2 ) ];
		if ( defined $y->{title} and $y->{title} =~ /$title_regex/ and defined $y->{url} and $y->{url} =~ /\.html$/ and $x->{url} !~ /\.html$/ ) {
			shift( @$res_arr );
		} elsif ( defined $y->{title} and $y->{title} =~ /$title_regex/ and defined $y->{url} and $y->{url} =~ /$chap_num_regex/ and $x->{url} !~ /$chap_num_regex/ ) {
			shift( @$res_arr );
		} else {
			last;
		}
	}

	#sort chapter url
	if ( $res_arr and defined $res_arr->[0]{url} and $res_arr->[0]{url} =~ /$chap_num_regex/ ) {
		my $trim_sub    = sub { my $s = $_[0]; $s =~ s/^.+\///; $s =~ s/\.html$//; return $s };
		my @sort_arr;
		if($self->{sort_chapter_url}){
			@sort_arr = sort { $trim_sub->( $a->{url} ) <=> $trim_sub->( $b->{url} ) } grep { $_->{url} =~ /$chap_num_regex/ } @$res_arr;
		}else{
			@sort_arr = @$res_arr;
		}
		my @s           = map { $trim_sub->( $_->{url} ) } @sort_arr;
		my $random_sort = 0;
		for my $i ( 0 .. $#s - 1 ) {
			$random_sort = 1 if ( $s[$i] > $s[ $i + 1 ] );
			last if ( $random_sort );
		}
		return \@sort_arr if ( $random_sort == 0 );
	}

	return $res_arr ;
} ## end sub guess_toc


sub parse_toc_page {
	my ( $self, $h, $r ) = @_;

	return $r->{toc} if ( exists $r->{toc} );

	my $ir = [];
	$ir =  $self->_parse_toc_page_by_path($h);
	$ir =  $self->_guess_toc_page( $h ) unless($ir);
	return unless($ir);

	my @chap = grep { exists $_->{url} and $_->{url} } @$ir;

	if ( $self->{sort_toc} ) {
		@chap = sort { $a->{url} cmp $b->{url} } @chap;
	}

	return unless(@chap);

	return \@chap;
} ## end sub parse_toc_page


sub parse_item_page {
	my ( $self, $h ) = @_;

	my %c;

	$c{content} ||= $self->scrape_element(
		$h,
		[
			{ path => $self->{content_path}, extract => 'HTML' },
			{ regex => $self->{content_regex} },
			$self->_config_rules( 'item_content_paths' ),
			{ path => '//div[@class="novel_content"]', extract => 'HTML' },
			{ path => '//div[@id="content"]', extract => 'HTML' },
		],
		#sub => $self->can( "tidy_writer_book" ),
	);

	$c{title} ||= $self->scrape_element(
		$h,
		[
			{ path => $self->{title_path}, extract => 'TEXT' },
			{ regex => $self->{title_regex} },
			$self->_config_rules( 'item_title_paths' ),
			{ path => '//h1', extract => 'TEXT' },
		],
		#sub => $self->can( "tidy_writer_book" ),
	);

	$c{next_url} = $self->scrape_element($h, [
			$self->_config_rules( 'next_item_page_paths' ),
			{ path => '//a[@id="next_url"]', extract =>'@href' },
			{ path  => '//a[contains(text(),"下一页")]',           extract => '@href' },
		]);

	my $r = $c{content} ? \%c : $self->_guess_item_page( $h );
	$r->{$_} //= $c{$_} for keys %c;
	$r->{content} = $self->tidy_content( $r->{content} );

	$r->{$_} ||= $NULL_CHAPTER{$_} for keys( %NULL_CHAPTER );
	return $r;
}


sub _guess_item_page {
	my ( $self, $h, %opt ) = @_;

	$$h =~ s#<!--.+?-->##sg;
	$$h =~ s#<script[^>]*>[^<]*</script>##isg;

	my $tree = HTML::TreeBuilder->new();
	$tree->parse( $$h );

	my @links = $tree->look_down( 'text', undef );
	for my $x ( @links ) {
		$x = { content => $x->as_HTML( '<>&' ) };
		$self->calc_content_wordnum( $x );
	}
	my @out_links = sort { $b->{word_num} <=> $a->{word_num} } @links;

	my $no_next_r;
	for my $r ( @out_links ) {
		next if ( $r->{content} =~ m#</(style|head|body|html)>#s );
		next if ( $r->{content} =~ m#^\s*<div id="footer">#s );
		next if ( $r->{content} =~ /(上|下)一(章|页|篇)/s );
		next if ( $r->{content} =~ m#</h(2|1)>#s );
		next if ( $r->{content} =~ m#All rights reserved#s );
		next if ( $r->{content} =~ m#(.+?</a>){5,}#s );

		$no_next_r = $r;
		last;
	}

	#my @grep_next_r = grep { $_->{content} =~ /(上|下)一(章|页|篇)\w{0,20}$/s and $_->{word_num} > 50 } @out_links;
	my @grep_next_r = grep { $_->{content} =~ /(上|下)一(章|页|篇)/s
			and $_->{word_num} > 50
	} @out_links;

	my $cc   = $no_next_r->{content};
	my $cc_n = $cc =~ s/(\n|<p[^>]*>|<br[^>]*>)//sg;
	return $no_next_r if ( ( $cc_n > 5 and $no_next_r->{word_num} > 50) or !@grep_next_r );

	return $grep_next_r[-1] || {};
} ## end sub _guess_item_page

sub normalize_toc {
	my ( $self, $arr, $base_url ) = @_;

	my %rem;
	for my $chap (@$arr){
		$chap = { url => $chap || '' } if ( ref( $chap ) ne 'HASH' );
		if ( $chap->{url} ) {
			$chap->{url} = $self->generate_abs_url( $chap->{url}, $base_url );
			$rem{ $chap->{url} }++;
		}
	}

	my $i = 0;
	my @res;
	for my $chap ( @$arr ) {
		if($chap->{url} and $rem{ $chap->{url} }>1){
			$rem{$chap->{url}}--;
		}else{
			++$i;
			$chap->{pid} //= $i;               #page id
			$chap->{id}  //= $i;               #item id
			$chap->{content} //= '';
			push @res, $chap  unless($chap->{content}=~m#正在手打中#s);
		}
	}

	while(@res and $res[-1]{content}=~m#正在手打中#s ){
		pop @res;
	}

	#$i = $arr->[-1]{id} if ( $#$arr >= 0 and exists $arr->[-1]{id} and $arr->[-1]{id} > $i );
	return wantarray ? ( \@res, $i ) : \@res;
} ## end sub normalize_toc

sub generate_abs_url {
	my ( $self, $url, $base_url ) = @_;
	return $url unless ( $base_url );
	return $url unless ( $base_url =~ /^https?:/ );
	my $abs_url = URI->new_abs( $url, $base_url )->as_string;
}

sub scrape_element {
	my ( $self, $h, $path_regex_list, %o ) = @_;

	my $c;
	for my $r ( @$path_regex_list ) {
		if($r->{regex}){
			$c = $self->scrape_element_regex($h, $r->{regex});
		}elsif($r->{path}){
			$c = $self->scrape_element_path($h, $r);
		}

		next unless ( $c );

		$c = $o{sub}->( $self, $c ) if ( exists $o{sub} );
		last if($c);
	}
	return $c;
}

sub scrape_element_path {
	my ( $self, $h, $o ) = @_;
	return unless($$h and $o and $o->{path});

	$o->{extract} ||= 'TEXT';

	my $parse = $o->{is_list}
	? scraper { process $o->{path},       'data[]' => $o->{extract}; }
	: scraper { process_first $o->{path}, 'data'   => $o->{extract}; };
	my $r = $parse->scrape( $h );

	return unless ($r);

	return $r->{data};
}

sub scrape_element_regex {
	my ( $self, $h, $reg ) = @_;
	return unless($$h and $reg);
	my ( $d ) = $$h =~ m#$reg#s;
	return $d;
}

sub filter_toc {
	my ( $self, $r, %o ) = @_;

	my $flist = $r->{toc};

	#$r->{item_num} //= $flist->[-1]{id} // scalar( @$flist );

	$flist->[$_]{content} = $self->tidy_content( $flist->[$_]{content} ) for ( 0 .. $#$flist );

	$flist = [ grep { $self->is_item_in_range( $_->{id}, $o{min_item_num}, $o{max_item_num} ) } @$flist ];

	$self->calc_content_wordnum( $_ ) for @$flist;

	$flist = [ grep { $_->{word_num} >= $o{min_content_word_num} } @$flist ]
	if ( $o{min_content_word_num} );

	$flist = [ grep { $_->{writer} eq $r->{writer} } @$flist ]
	if ( $o{only_poster} );

	$flist = [ grep { $_->{content} =~ /$o{grep_content}/s } @$flist ]
	if ( $o{grep_content} );

	$flist = [ grep { $_->{content} !~ /$o{filter_content}/s } @$flist ]
	if ( $o{filter_content} );

	$flist = [ grep { defined $_->{content} and $_->{content} =~ /\S/s } @$flist ];

	$r->{toc} = $flist || [];

	return $self;
} ## end sub filter_toc

sub is_item_in_range {
	my ( $self, $id, $min, $max ) = @_;
	return 1 unless ( $id );
	return 0 if ( $min and $id < $min );
	return 0 if ( $max and $id > $max );
	return 1;
}

sub is_list_overflow {
	my ( $self, $r, $max ) = @_;

	return unless ( $max );

	my $item_num = scalar( @$r );
	my $id        = $r->[-1]{id} // $item_num;
	return if ( $id < $max );

	$#{$r} = $max - 1;
	return 1;
}

sub calc_content_wordnum {
	my ( $self, $f ) = @_;
	return if ( $f->{word_num} );
	my $wd = $f->{content} || '';
	$wd =~ s/<[^>]+>//gs;
	$wd =~ s/\s+//sg;
	$f->{word_num} = $wd =~ s/\S//gs;
	return $f;
}

sub tidy_writer_book {
	my ( $self, $c ) = @_;
	return unless ( defined $c );
	for ( $c ) {
		s/作\s*者：//;
		s/^\s*作者-\s*//;
		s/小说全集//;
		s/作品全集//;
		s/专栏//;
		s/^.*版权属于作者([^,]+)$/$1/;
		s/\s*最新章节\s*$//;
		s/全文阅读//;
		s/在线阅读//;
		s/全集下载//;
		s/章节目录//;
		s/^\s*《(.*)》\s*$/$1/;
		s/^\s+|\s+$//g;
		s/\s+//g;
	}
	return $c;
} ## end sub tidy_writer_book

sub tidy_content {
	my ( $self, $c ) = @_;
	for ( $c ) {
		last unless ( $c );
		s#
		##sg;
		s#　#\n#sg;
		s#\s{5,}#\n#sg;
		s#<script(\s+[^>]+\>|\>)[^<]*</script>##sg;
		s#\s*\<[^>]+?\>#\n#sg;
		s{\n+}{\n}sg;
		s{\s*(\S.*?)\s*\n}{\n<p>$1</p>}sg;
		s#\s+上一章\s+.+?下一章.+$##s;
		s#[^\n]+加入书签[^\n]+##s;
	}
	return $c;
}

sub tidy_string {
	my ( $self, $c ) = @_;
	$c ||= '';
	for ( $c ) {
		s/^\s+|\s+$//gs;
		s/[\*\/\\\[\(\)]+//g;
		s/[[:punct:]]//sg;
		s/[\]\s+\/\\]/-/g;
	}

	return $c;
}

sub get_inner_html {
	my ( $self, $h ) = @_;

	return '' unless ( $h );

	my $head_i = index( $h, '>' );
	substr( $h, 0, $head_i + 1 ) = '';

	my $tail_i = rindex( $h, '<' );
	substr( $h, $tail_i ) = '';

	return $h;
}

sub unescape_js {
	my ( $self, $s ) = @_;
	$s =~ s/%u([0-9a-f]{4})/chr(hex($1))/eigs;
	$s =~ s/%([0-9a-f]{2})/chr(hex($1))/eigs;
	return $s;
}

sub encode_cjk_for_url {
	my ( $self, $key ) = @_;
	my $b = uc( unpack( "H*", encode( $self->charset(), $key ) ) );
	$b =~ s/(..)/%$1/g;
	return $b;
}


1;
