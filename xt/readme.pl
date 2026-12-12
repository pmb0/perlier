#!/usr/bin/env perl
# Regenerates the generated sections of README.md: each of examples/*.pl as
# written and after perlier, and the same code written two ways
# (examples/perltidy/*.pl) after perltidy (defaults) and after perlier.
# Fails if other Perl in the README is not formatted.
#   perl xt/readme.pl           rewrite README.md
#   perl xt/readme.pl --check   exit 1 if README.md is out of date
use v5.26;
use warnings;
use feature qw(signatures);
no warnings qw(experimental::signatures);
use FindBin;
use lib "$FindBin::RealBin/../lib", "$FindBin::RealBin/../blib/arch";
use IPC::Run3 qw(run3);
use Perlier;

my $root = "$FindBin::RealBin/..";
my $readme = "$root/README.md";
my $check = @ARGV && $ARGV[0] eq '--check';

my $perlier = Perlier->new(verify => 0);
my $text = slurp($readme);
my %section = (examples => examples(), perltidy => perltidy());
my $new = $text;
my $prose = $text;
for my $name (sort keys %section) {
  my ($start, $end) = ("<!-- $name:start -->", "<!-- $name:end -->");
  die "README.md lacks the $start/$end markers\n"
    if $text !~ /\Q$start\E.*\Q$end\E/s;
  $new =~ s/\Q$start\E.*\Q$end\E/$start\n$section{$name}$end/s;
  $prose =~ s/\Q$start\E.*\Q$end\E//s;
}

# The README's own Perl must be what perlier makes of it
for my $code ($prose =~ /^```perl\n(.*?)^```/msg) {
  my ($formatted) = $perlier->format_text($code);
  die "README.md has Perl that perlier formats differently:\n$code"
    if $formatted ne $code;
}

if ($check) {
  say $new eq $text
    ? 'README.md is up to date'
    : 'README.md is out of date: run perl xt/readme.pl';
  exit($new eq $text ? 0 : 1);
}
open my $fh, '>:raw', $readme or die "$readme: $!";
print {$fh} $new;

# Per example: its title, then the code as written and after perlier, one
# above the other: side by side, two 60-column code blocks overflow
# GitHub's 838 pixels. The most telling ones are shown, the rest folded, so
# the README stays readable.
my %SHOWN = map { $_ => 1 } qw(01-callbacks 07-operator-chains 10-hashes);

sub examples() {
  my ($shown, $folded) = ('', '');
  for my $file (sort glob "$root/examples/*.pl") {
    my $src = slurp($file);
    my ($title) = $src =~ /^#: (.*)$/m;
    $src =~ s/^#:.*\n//mg;
    my ($formatted) = $perlier->format_text($src);
    my ($name) = $file =~ m{([^/]+)\.pl\z};
    my $example = block('written', $src) . block('perlier', $formatted);
    if ($SHOWN{$name}) {
      $shown .= "### $title\n\n$example";
    } else {
      $folded .=
        "<details>\n<summary>$title</summary>\n\n$example</details>\n\n";
    }
  }
  return $shown . $folded;
}

# One piece of code written two ways: perltidy keeps them apart, perlier
# makes them one
sub perltidy() {
  my ($out, %perlier) = ('');
  for my $file (sort glob "$root/examples/perltidy/*.pl") {
    my $src = slurp($file);
    my $tidy = run(['perltidy', '-npro', '-st', '-se'], $src);
    ($perlier{$file}) = $perlier->format_text($src);
    $out .= block('written', $src) . block('perltidy', $tidy);
  }
  my ($one, @more) = values %perlier;
  die "examples/perltidy/: perlier formats them differently\n"
    if grep { $_ ne $one } @more;
  return $out . block('perlier, for both', $one);
}

sub block($label, $code) {
  $code =~ s/\n*\z/\n/;
  return "$label:\n\n```perl\n$code```\n\n";
}

sub run($cmd, $in) {
  run3 $cmd, \$in, \my $out, \my $err;
  die "@$cmd: $err" if $?;
  return $out;
}

sub slurp($file) {
  open my $fh, '<:raw', $file or die "$file: $!";
  local $/;
  return <$fh>;
}
