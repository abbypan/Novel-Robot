# ABSTRACT: http:://www.lofter.com
package Novel::Robot::Parser::lofter;
use strict;
use warnings;
use utf8;

use base 'Novel::Robot::Parser';

use Encode;
use Web::Scraper;
use JSON;

sub charset { 'utf8' }

sub class { 'tiezi' }

sub domain { 'lofter.com' }

sub extract_content {
  my ( $self, $book, $h ) = @_;
  my $r = scraper {
    process '//ul[@class="m-list"]//li',
      'artical[]' => { url => 'HTML', };
    process '//h2//a',
      'chapter[]' => {
      title => 'TEXT',
      url   => '@href'
      };
    process '//a[@class="title"] | //a[@class="readall"]',
      'chap[]' => {
      title => 'TEXT',
      url   => '@href'
      };
  };
  my $res_r = $r->scrape( $h );
  my $chap_r =
      ( $res_r->{artical} and @{ $res_r->{artical} } ) ? $res_r->{artical}
    : ( $res_r->{chapter} and @{ $res_r->{chapter} } ) ? $res_r->{chapter}
    : ( $res_r->{chap}    and @{ $res_r->{chap} } )    ? $res_r->{chap}
    :                                                    undef;
  return unless ( $chap_r and @$chap_r );
  if ( $res_r->{artical} ) {
    ( $_->{title} ) = $_->{url} =~ m#<strong>(.+?)</strong>#s for @$chap_r;
    ( $_->{url} )   = $_->{url} =~ m#<a href="([^"]+)">#s     for @$chap_r;
  }
  my @chap_t = grep { $_->{url} =~ m#/post/# } @$chap_r;

  return unless ( @chap_t );
  my @chap_tidy = grep { $_->{title} =~ /$book/i } @chap_t;
  return \@chap_tidy;
} ## end sub extract_content

sub gen_next_search_url {
  my ( $self, $start_u, $i, $h ) = @_;
  return "$start_u&page=$i";
}

sub gen_next_tag_url {
  my ( $self, $start_u, $i, $h ) = @_;
  return "$start_u?page=$i";
}

sub extract_item {
  my ( $self, $c ) = @_;
  #my $c = $self->{browser}->request_url( $r->{url} );
  my $r = {};
  #$r->{content} = $self->scrape_element_try($c, [
          #{ path =>  '//div[starts-with(@class,"m-post")]', 'extract' => 'HTML' },
          #{ path =>  '//div[@class="txtcont"]',  'extract' => 'HTML' },
          #{ path =>  '//div[@class="content"]',  'extract' => 'HTML' },
          #{ path =>  '//div[@class="postdesc"]', 'extract' => 'HTML' },
          #{ path =>  '//div[@class="article"]',  'extract' => 'HTML' },
          #{ path =>  '//div[@class="post-ctc"]',  'extract' => 'HTML' },
      #]);

  my ($js) = $c=~m#<script>window\.__initialize_data__ =(.+?)<\/script>#s; 
  my $js_r = decode_json(encode("utf8", $js));
  my $post = $js_r->{postData}{data}{postData}{postView};
  $r->{title} = $post->{title};
  $r->{content} = $post->{textPostView}{content};

  return $r;
}

1;
