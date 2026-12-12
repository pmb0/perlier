package Perlier;
use v5.26;
use warnings;
use feature qw(signatures);
no warnings qw(experimental::signatures);

use version;
our $VERSION = version->declare('0.1.0');

use Encode ();

use Perlier::Formatter;
use Perlier::Printer qw(print_doc);
use Perlier::Tree;
use Perlier::Verify;

sub new ($class, %opt) {
  my $self = bless {
    width => $opt{width} // 80,
    inc => $opt{inc} // [],
    verify => $opt{verify} // !!1,
  },
    $class;
  return $self;
}

sub parse ($self, $text) {
  return Perlier::Tree->parse($text);
}

# Text in, text out (decoded characters), no checks.
sub format_text ($self, $text) {
  my $f = Perlier::Formatter->new(src => $text);
  my $doc = $f->format_tree($self->parse($text)->root_node);
  return (print_doc($doc, width => $self->{width}), [$f->verbatim_regions]);
}

# Bytes in, a Perlier::Result out. The formatted text is only offered when
# it compiles to the same program, keeps every comment, and is stable.
# $file, if given, is where the code lives: it is compiled as if from there.
sub format_source ($self, $bytes, $file = undef) {
  my ($text, $encoding) = _decode($bytes);
  my ($out, $verbatim) = $self->format_text($text);
  my $out_bytes = Encode::encode($encoding, $out);
  my %res = (input => $bytes, output => $out_bytes, verbatim => $verbatim);

  return Perlier::Result->new(%res, status => 'unchanged')
    if $out_bytes eq $bytes;
  return Perlier::Result->new(%res, status => 'formatted') if !$self->{verify};

  my ($again) = $self->format_text($out);
  return Perlier::Result->new(
    %res,
    status => 'refused',
    reason => 'not idempotent',
    second => $again,
  )
    if $again ne $out;

  my $v = Perlier::Verify->new(
    perlier => $self,
    inc => $self->{inc},
    file => $file,
  );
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
use v5.26;
use warnings;
use feature qw(signatures);
no warnings qw(experimental::signatures);

use constant STATUS => { map { $_ => $_ } qw(formatted unchanged refused) };

sub new ($class, %f) {
  die "unknown status $f{status}" if !STATUS->{$f{status}};
  return bless { %f }, $class;
}

sub status ($self) {
  return $self->{status};
}
sub reason ($self) {
  return $self->{reason};
}
sub output ($self) {
  return $self->{output};
}
sub input ($self) {
  return $self->{input};
}
sub verbatim ($self) {
  return @{$self->{verbatim}};
}
sub second ($self) {
  return $self->{second};
}
sub is_refused ($self) {
  return $self->{status} eq 'refused';
}
sub changed ($self) {
  return $self->{status} eq 'formatted';
}

1;

__END__

=encoding utf-8

=head1 NAME

Perlier - an opinionated formatter for Perl, in the spirit of Prettier

=head1 SYNOPSIS

  perlier --write lib/My/Module.pm

  use Perlier;
  my $result = Perlier->new->format_source($bytes);
  print $result->output if !$result->is_refused;

=head1 DESCRIPTION

One style, no options except the line width (default 80, indentation 2):
the same code always comes out the same, however it was laid out. Layout
decisions follow Prettier. Each result is verified: the original and the
formatted code must compile to the same op tree (L<B::Deparse>), keep every
comment, POD and heredoc, and format to themselves again. A file that fails
is left alone.

See L<perlier> for the command line, and the README at
L<https://github.com/pmb0/perlier> for examples.

=head1 METHODS

=head2 new

  my $perlier = Perlier->new(width => 80, inc => \@dirs, verify => 1);

C<inc>: library paths for compiling the code to verify it.

=head2 format_source

  my $result = $perlier->format_source($bytes, $file);

C<$file> (optional) is the path the code was read from: verification
compiles the code as if it ran from there (C<$0>, C<__FILE__>, L<FindBin>).
Returns a result with C<status> (C<formatted>, C<unchanged> or C<refused>),
C<output> (bytes) and, if refused, C<reason>.

=head1 LICENSE

Copyright (C) 2026 Philipp Busse.

This library is free software; you can redistribute it and/or modify it
under the same terms as Perl itself.

It includes tree-sitter (L<https://github.com/tree-sitter/tree-sitter>) and
the generated sources of tree-sitter-perl
(L<https://github.com/tree-sitter-perl/tree-sitter-perl>), both under the MIT
license: see vendor/*/LICENSE in the distribution.

=head1 AUTHOR

Philipp Busse E<lt>pmb@heise.deE<gt>

=cut
