package Perlier;
use v5.26;
use warnings;
use feature qw(signatures);
no warnings qw(experimental::signatures);

use version;
our $VERSION = version->declare('1.1.0');

use Encode ();

use Perlier::Config;
use Perlier::Formatter;
use Perlier::Printer qw(print_doc);
use Perlier::Tree;
use Perlier::Verify;

sub new($class, %arg) {
  my ($inc, $verify, $stable) = delete @arg{qw(inc verify check_stable)};
  return bless {
    options => { Perlier::Config::layout(%arg) },
    inc => $inc // [],
    verify => $verify // !!1,
    check_stable => $stable // !!1,
  }, $class;
}

# With the options of the configuration files above $file; %arg wins
sub for_file($class, $file, %arg) {
  return $class->new(%{Perlier::Config::for_file($file)}, %arg);
}

sub options($self) {
  return { %{$self->{options}} };
}

sub parse($self, $text) {
  return Perlier::Tree->parse($text);
}

# Text in, text out (decoded characters), no checks.
sub format_text($self, $text) {
  return $self->_format($text, {});
}

# $keep: the statements to leave as written, by Perlier::Formatter::key
sub _format($self, $text, $keep) {
  my $o = $self->{options};
  my $f = Perlier::Formatter->new(
    src => $text,
    trailing_comma => $o->{trailing_comma} ne 'none',
    bracket_spacing => $o->{bracket_spacing},
    keep => $keep,
  );
  my $doc = $f->format_tree($self->parse($text)->root_node);
  my $out = print_doc(
    $doc,
    width => $o->{print_width},
    tab_width => $o->{tab_width},
    use_tabs => $o->{use_tabs},
  );
  # The data section is the program's input, not code: its bytes stay
  my $data = length($f->data_section // '');
  my $code = substr $out, 0, length($out) - ($data ? $data + 1 : 0);
  my $tail = substr $out, length $code;
  $out = _line_endings($code, $text, $o->{end_of_line}) . $tail;
  return ($out, [$f->verbatim_regions]);
}

# The printer ends lines with \n; code kept as written may bring \r\n.
# Heredocs and strings over several lines change with them: verification
# then refuses the file.
sub _line_endings($out, $text, $eol) {
  $eol = $text =~ /\A[^\n]*\r\n/ ? 'crlf' : 'lf' if $eol eq 'auto';
  $out =~ s/\r\n/\n/g;
  $out =~ s/\n/\r\n/g if $eol eq 'crlf';
  return $out;
}

# Bytes in, a Perlier::Result out. The formatted text is only offered when
# it compiles to the same program, keeps every comment, and is stable.
# $file, if given, is where the code lives: it is compiled as if from there.
# Where the file fails as a whole, the statements that fail are left as
# written and the rest is formatted, if that passes.
sub format_source($self, $bytes, $file = undef) {
  my ($text, $encoding) = _decode($bytes);
  my $source = {
    text => $text,
    bytes => $bytes,
    encoding => $encoding,
    verify => Perlier::Verify->new(
      perlier => $self,
      inc => $self->{inc},
      file => $file,
    ),
  };
  my $try = $self->_try($source, []);
  if (defined $try->{why} && !Perlier::Verify->about_original($try->{why})) {
    $try = $self->_keep($source, $try);
  }
  my %res = (
    input => $bytes,
    output => $try->{output},
    verbatim => $try->{verbatim},
    kept => [
      map {
        [$_->{why}, Perlier::Formatter::lines($text, $_->{node})]
      } @{$try->{kept}},
    ],
  );
  return Perlier::Result->new(
    %res,
    status => 'refused',
    reason => $try->{why},
    second => $try->{second},
  ) if defined $try->{why};
  return Perlier::Result->new(
    %res,
    status => $try->{output} eq $bytes ? 'unchanged' : 'formatted',
  );
}

# The result with the statements of @$kept (units, see _units) left as
# written, and why it fails, if it does
sub _try($self, $source, $kept) {
  my ($text, $bytes) = @$source{qw(text bytes)};
  my ($out, $verbatim) = $self->_format(
    $text,
    _keys(map { $_->{node} } @$kept),
  );
  my $out_bytes = Encode::encode($source->{encoding}, $out);
  my %try = (output => $out_bytes, verbatim => $verbatim, kept => $kept);
  return \%try if $out_bytes eq $bytes || !$self->{verify};

  # Code left as written is often code the grammar misreads, and may come
  # out differently the next time: worth checking whatever the options.
  # The same statements stay as written in the result, as they fail again.
  if ($self->{check_stable} || @$kept) {
    my $root = @$kept && $self->parse($out)->root_node;
    my @same = map { _unit_at($root, $_->{path}) } @$kept;
    return { %try, why => 'not idempotent' } if grep { !defined } @same;
    my ($again) = $self->_format($out, _keys(@same));
    return { %try, why => 'not idempotent', second => $again }
      if $again ne $out;
  }
  my $why = $source->{verify}->differences($text, $out, $bytes, $out_bytes);
  return { %try, why => $why };
}

sub _keys(@nodes) {
  return { map { Perlier::Formatter::key($_) => 1 } @nodes };
}

# Statements left as written, one by one, until the rest passes: bisection
# over the statements of the file finds k that fail among n in about
# 2k*log2(n) verifications. A statement that fails, if it is a package,
# class or sub with a body, then gets the same over its body's statements,
# and so on down.
# $failed is the result that failed as a whole: it is returned if leaving
# all of the file's statements as written fails too, or if the search takes
# more verifications than finding about MOST_KEPT statements would.
use constant MOST_KEPT => 4;

sub _keep($self, $source, $failed) {
  my @units = _units($self->parse($source->{text})->root_node);
  return $failed if !@units;
  my $n = scalar map { ($_, _inner($_)) } @units;
  my $limit = 3 + MOST_KEPT * (2 * length(sprintf '%b', $n) + 2);
  my ($runs, %tried) = (0, '' => $failed);
  my $test = sub ($kept) {
    my $id = join ',', sort map { $_->{id} } @$kept;
    return $tried{$id} //= do {
      die { over_budget => 1 } if ++$runs > $limit;
      $self->_try($source, $kept);
    };
  };
  my $result = eval {
    return undef if defined $test->(\@units)->{why};
    my @kept = $self->_search(\@units, [], $failed->{why}, $test);
    my @todo = grep { _inner($_) } @kept;
    while (my $unit = shift @todo) {
      my @rest = grep { $_ != $unit } @kept;
      my $without = $test->(\@rest);
      if (!defined $without->{why}) {
        @kept = @rest;
        next;
      }
      my @inner = _inner($unit);
      next if defined $test->([@rest, @inner])->{why};
      my @found = $self->_search(\@inner, \@rest, $without->{why}, $test);
      @kept = (@rest, @found);
      push @todo, grep { _inner($_) } @found;
    }
    @kept = sort { $a->{node}->start_char <=> $b->{node}->start_char } @kept;
    my $final = $test->(\@kept);
    defined $final->{why} ? undef : { %$final, kept => \@kept };
  };
  return $result // $failed if !$@;
  die $@ if ref $@ ne 'HASH' || !$@->{over_budget};
  return {
    %$failed,
    why =>
      "$failed->{why}; no statements to leave as written found in " .
      "$limit verifications",
  };
}

# Leaving $base as written fails with $why, leaving @$units as well passes.
# Returns the units of @$units that must stay as written, each with why it
# fails when formatted.
sub _search($self, $units, $base, $why, $test) {
  return { %{$units->[0]}, why => $why } if @$units == 1;
  my $half = int(@$units / 2);
  my @first = @$units[0 .. $half - 1];
  my @second = @$units[$half .. $#$units];
  my $with_first = $test->([@$base, @first]);
  return $self->_search(\@first, $base, $why, $test)
    if !defined $with_first->{why};
  my @need = $self->_search(
    \@second,
    [@$base, @first],
    $with_first->{why},
    $test,
  );
  my $without_first = $test->([@$base, @need]);
  return @need if !defined $without_first->{why};
  return (
    $self->_search(\@first, [@$base, @need], $without_first->{why}, $test),
    @need,
  );
}

my %NOT_A_UNIT = map { $_ => 1 } qw(comment pod ERROR heredoc_content);
my %HAS_BODY = map { $_ => 1 } qw(
  package_statement class_statement subroutine_declaration_statement
  method_declaration_statement
);

# What may be left as written: the statements below $node, up to __END__.
# A path of indexes names each across the original and the result.
sub _units($node, @path) {
  my @units;
  for my $k ($node->child_nodes) {
    last if $k->type eq 'eof_marker';
    next if !$k->is_named || $k->is_missing || $NOT_A_UNIT{$k->type};
    my @at = (@path, scalar @units);
    push @units, { node => $k, path => \@at, id => join('.', @at) };
  }
  return @units;
}

# The statements of a package's, class's or sub's body
sub _inner($unit) {
  return if !$HAS_BODY{$unit->{node}->type};
  my ($body) = grep { $_->type eq 'block' } $unit->{node}->child_nodes;
  return $body ? _units($body, @{$unit->{path}}) : ();
}

sub _unit_at($root, $path) {
  my ($first, @rest) = @$path;
  my $unit = (_units($root))[$first];
  $unit = $unit && (_inner($unit))[$_] for @rest;
  return $unit && $unit->{node};
}

sub _decode($bytes) {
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

sub new($class, %f) {
  die "unknown status $f{status}" if !STATUS->{$f{status}};
  return bless { %f }, $class;
}

sub status($self) {
  return $self->{status};
}
sub reason($self) {
  return $self->{reason};
}
sub output($self) {
  return $self->{output};
}
sub input($self) {
  return $self->{input};
}
sub verbatim($self) {
  return @{$self->{verbatim}};
}
# Statements left as written because they failed formatted:
# [reason, first line, last line]
sub kept($self) {
  return @{$self->{kept} // []};
}
sub second($self) {
  return $self->{second};
}
sub is_refused($self) {
  return $self->{status} eq 'refused';
}
sub changed($self) {
  return $self->{status} eq 'formatted';
}

1;

__END__

=encoding utf-8

=head1 NAME

Perlier - an opinionated formatter for Perl, in the spirit of Prettier

=head1 SYNOPSIS

  perlier --write lib t

  use Perlier;
  my $result = Perlier->for_file($path)->format_source($bytes, $path);
  print $result->output if !$result->is_refused;

=head1 DESCRIPTION

Layout follows Prettier: the same code always comes out the same, however it
was laid out. Each result is verified: the original and the formatted code
must compile to the same op tree (L<B::Deparse>), keep every comment, POD and
heredoc, and format to themselves again. A statement that fails is left as
written, and the rest formatted; a file that fails even so is left alone.

See L<perlier> for the command line, and the README at
L<https://github.com/pmb0/perlier> for examples.

=head1 OPTIONS

Prettier's options that mean something for Perl, with Prettier's defaults:

  print_width     80        printWidth
  tab_width       2         tabWidth
  use_tabs        false     useTabs
  trailing_comma  'all'     trailingComma: all, es5 (= all) or none
  bracket_spacing true      bracketSpacing: { a => 1 } or {a => 1}
  end_of_line     'lf'      endOfLine: lf, crlf or auto

They are read from the nearest F<.prettierrc> above a file, and the nearest
F<.perlierrc> on top of it (JSON or YAML, also with the extensions
F<.json>, F<.yaml> and F<.yml>), with Prettier's C<overrides>. Other options
are ignored, except perlier's own C<includePaths>: directories relative to
the configuration file, added to C<inc>.

=head1 METHODS

=head2 new

  my $perlier = Perlier->new(%options, inc => \@dirs, verify => 1);

C<%options>: see L</OPTIONS>. C<inc>: library paths for compiling the code
to verify it. C<verify>: whether to verify (default true). C<check_stable>:
whether a verified result must also format to itself (default true).

=head2 for_file

  my $perlier = Perlier->for_file($path, %arguments);

Like C<new>, with the options of the configuration files for C<$path>;
C<%arguments> win.

=head2 format_source

  my $result = $perlier->format_source($bytes, $path);

C<$path> (optional) is the file the code was read from: verification
compiles the code as if it ran from there (C<$0>, C<__FILE__>, L<FindBin>).
Returns a result with C<status> (C<formatted>, C<unchanged> or C<refused>),
C<output> (bytes), if refused, C<reason>, and C<kept>: the statements left
as written because they failed formatted, each as C<[reason, first line,
last line]>.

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
