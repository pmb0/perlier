package Perlier;
use v5.36;

our $VERSION = '0.001';

use Encode ();
use File::Basename qw(dirname);
use File::Spec;
use Text::Treesitter;

use Perlier::Formatter;
use Perlier::Printer qw(print_doc);
use Perlier::Verify;

sub new ($class, %opt) {
  my $self = bless {
    width   => $opt{width} // 80,
    inc     => $opt{inc} // [],
    verify  => $opt{verify} // !!1,
    grammar => $opt{grammar} // $ENV{PERLIER_GRAMMAR} // _default_grammar(),
  }, $class;
  return $self;
}

sub _default_grammar () {
  my $dist = File::Spec->catdir(dirname(__FILE__), File::Spec->updir);
  return File::Spec->catfile($dist, 'share', 'tree-sitter-perl.so');
}

sub _ts ($self) {
  return $self->{ts} //= do {
    die "grammar not built: $self->{grammar} (run script/build-grammar)\n"
      if !-e $self->{grammar};
    Text::Treesitter->new(
      lang_name => 'perl',
      lang_lib  => $self->{grammar},
      lang_dir  => dirname($self->{grammar}),
    );
  };
}

sub parse ($self, $text) { return $self->_ts->parse_string($text) }

# Text in, text out (decoded characters), no checks.
sub format_text ($self, $text) {
  my $f = Perlier::Formatter->new(src => $text);
  my $doc = $f->format_tree($self->parse($text)->root_node);
  return (print_doc($doc, width => $self->{width}), [$f->verbatim_regions]);
}

# Bytes in, a Perlier::Result out. The formatted text is only offered when
# it compiles to the same program, keeps every comment, and is stable.
sub format_source ($self, $bytes) {
  my ($text, $encoding) = _decode($bytes);
  my ($out, $verbatim) = $self->format_text($text);
  my $out_bytes = Encode::encode($encoding, $out);
  my %res = (input => $bytes, output => $out_bytes, verbatim => $verbatim);

  return Perlier::Result->new(%res, status => 'unchanged') if $out_bytes eq $bytes;
  return Perlier::Result->new(%res, status => 'formatted') if !$self->{verify};

  my ($again) = $self->format_text($out);
  return Perlier::Result->new(%res, status => 'refused', reason => 'not idempotent', second => $again)
    if $again ne $out;

  my $v = Perlier::Verify->new(perlier => $self, inc => $self->{inc});
  if (my $why = $v->differences($text, $out, $bytes, $out_bytes)) {
    return Perlier::Result->new(%res, status => 'refused', reason => $why);
  }
  return Perlier::Result->new(%res, status => 'formatted');
}

sub _decode ($bytes) {
  my $copy = $bytes;
  my $text = eval { Encode::decode('UTF-8', $copy, Encode::FB_CROAK()) };
  return ($text, 'UTF-8') if defined $text;
  return (Encode::decode('latin1', $bytes), 'latin1');
}

package Perlier::Result;
use v5.36;

use constant STATUS => { map { $_ => $_ } qw(formatted unchanged refused) };

sub new ($class, %f) {
  die "unknown status $f{status}" if !STATUS->{ $f{status} };
  return bless {%f}, $class;
}

sub status   ($self) { return $self->{status} }
sub reason   ($self) { return $self->{reason} }
sub output   ($self) { return $self->{output} }
sub input    ($self) { return $self->{input} }
sub verbatim ($self) { return @{ $self->{verbatim} } }
sub second   ($self) { return $self->{second} }
sub is_refused ($self) { return $self->{status} eq 'refused' }
sub changed  ($self) { return $self->{status} eq 'formatted' }

1;
