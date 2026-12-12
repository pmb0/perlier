package Perlier::Config;
use v5.26;
use warnings;
use feature qw(signatures);
no warnings qw(experimental::signatures);

# The options of a file: Prettier's own, from the nearest .prettierrc, with
# the nearest .perlierrc on top. A project shares its .prettierrc with its
# other languages and tunes Perl in .perlierrc. Options perlier does not
# know are some other language's: ignored, as Prettier does. Not read:
# package.json's "prettier" key and the JavaScript and TOML forms.

use Cwd ();
use File::Basename qw(basename dirname);
use File::Spec;
use JSON::PP ();
use Perlier::Glob qw(glob_regex);
use Time::HiRes ();

# Prettier's name => [perlier's name, value check and conversion]
my %OPTIONS = (
  printWidth => [print_width => \&_positive],
  tabWidth => [tab_width => \&_positive],
  useTabs => [use_tabs => \&_boolean],
  trailingComma => [trailing_comma => _one_of(qw(all es5 none))],
  bracketSpacing => [bracket_spacing => \&_boolean],
  # CR alone does not end a line in Perl
  endOfLine => [end_of_line => _one_of(qw(lf crlf auto))],
);
my %PRETTIER_NAME = map { $OPTIONS{$_}[0] => $_ } keys %OPTIONS;

our %DEFAULTS = (
  print_width => 80,
  tab_width => 2,
  use_tabs => !!0,
  trailing_comma => 'all',
  bracket_spacing => !!1,
  end_of_line => 'lf',
);

my @EXTENSIONS = ('', '.json', '.yaml', '.yml');

# perlier's options for $file, from the configuration files above it
sub for_file ($file) {
  # The directory the file is really in, `..` and symbolic links resolved
  my $dir =
    Cwd::abs_path(dirname(File::Spec->rel2abs($file))) //
    die "$file: no such directory\n";
  my $path = File::Spec->catfile($dir, basename($file));
  my %opt;
  for my $name (qw(.prettierrc .perlierrc)) {
    my $config = _nearest($name, $dir) // next;
    %opt = (%opt, _options_for($config, $path));
  }
  return \%opt;
}

# All layout options, the defaults where %opt has none
sub layout (%opt) {
  return (%DEFAULTS, checked(%opt));
}

# Options by perlier's names, as Perlier->new takes them: checked, with
# true and false as perl's
sub checked (%opt) {
  for my $key (sort keys %opt) {
    my $prettier = $PRETTIER_NAME{$key} // die "unknown option '$key'\n";
    my ($ok, $v) = $OPTIONS{$prettier}[1]->($opt{$key});
    die "$prettier: $v\n" if !$ok;
    $opt{$key} = $v;
  }
  return %opt;
}

# Files of a project share their configuration: where it is and what it says
# are looked up once per directory and file, as Prettier does. A changed
# file is read again; clear_cache forgets where they are.
my (%nearest, %read);

sub clear_cache () {
  %nearest = %read = ();
  return;
}

sub _nearest ($name, $dir) {
  my $found = $nearest{$name}{$dir} //= [_find_nearest($name, $dir)];
  return $found->[0];
}

sub _find_nearest ($name, $dir) {
  while (1) {
    for my $ext (@EXTENSIONS) {
      my $file = File::Spec->catfile($dir, "$name$ext");
      return $file if -f $file;
    }
    my $up = dirname($dir);
    return if $up eq $dir;
    $dir = $up;
  }
}

# The file's options, then those of each matching override
sub _options_for ($config, $path) {
  my $data = _read($config);
  die "$config: not a mapping\n" if ref $data ne 'HASH';
  my %opt = _translate($config, $data);
  # perlier's own: where the modules the code uses are, for verifying it
  if (defined(my $paths = $data->{includePaths})) {
    die "$config: includePaths: not a list of directories\n"
      if ref $paths ne 'ARRAY' || grep { !defined || ref } @$paths;
    $opt{inc} = [map { File::Spec->rel2abs($_, dirname($config)) } @$paths];
  }
  my $rel = File::Spec->abs2rel($path, dirname($config));
  my $overrides = $data->{overrides} // [];
  die "$config: overrides: not a list\n" if ref $overrides ne 'ARRAY';
  for my $o (@$overrides) {
    die "$config: overrides: an entry is not a mapping\n" if ref $o ne 'HASH';
    next
      if !_matches($config, $o->{files}, $rel) ||
        _matches($config, $o->{excludeFiles}, $rel);
    my $options = $o->{options} // {};
    die "$config: overrides: options: not a mapping\n"
      if ref $options ne 'HASH';
    die "$config: overrides: includePaths applies to the whole project\n"
      if exists $options->{includePaths};
    %opt = (%opt, _translate($config, $options));
  }
  return %opt;
}

sub _translate ($config, $data) {
  my %opt;
  for my $key (sort keys %$data) {
    my ($name, $check) = @{$OPTIONS{$key} // next};
    my ($ok, $v) = $check->($data->{$key});
    die "$config: $key: $v\n" if !$ok;
    $opt{$name} = $v;
  }
  return %opt;
}

# JSON or YAML: an extensionless rc file may be either
sub _read ($file) {
  my $stamp = join ',', (Time::HiRes::stat($file))[1, 7, 9];
  my $cached = $read{$file};
  return $cached->[1] if $cached && $cached->[0] eq $stamp;
  my $data = _parse($file);
  $read{$file} = [$stamp, $data];
  return $data;
}

sub _parse ($file) {
  my $text = do {
    open my $fh, '<:raw', $file or die "$file: $!\n";
    local $/;
    <$fh>;
  };
  my $yaml = $file =~ /\.ya?ml\z/;
  if (!$yaml) {
    my $data = eval { JSON::PP->new->relaxed->decode($text) };
    return $data if defined $data;
    die "$file: $@" if $file =~ /\.json\z/;
  }
  # Only YAML configurations need the YAML parser
  require YAML::PP;
  my $data = eval { YAML::PP->new(boolean => 'JSON::PP')->load_string($text) };
  die "$file: " . ($yaml ? $@ : "neither JSON nor YAML\n") if $@;
  return $data // {}; # only comments
}

# Prettier's globs: a pattern without / matches the file name anywhere
sub _matches ($config, $patterns, $rel) {
  return !!0 if !defined $patterns;
  for my $p (ref $patterns eq 'ARRAY' ? @$patterns : $patterns) {
    die "$config: overrides: files: not a glob or a list of globs\n" if ref $p;
    my $subject = $p =~ m{/} ? $rel : basename($rel);
    return !!1 if $subject =~ _glob($config, $p);
  }
  return !!0;
}

sub _glob ($config, $glob) {
  my $re = eval { glob_regex($glob) };
  die "$config: overrides: files: $@" if !$re;
  return $re;
}

# Each check returns (1, the value as perlier keeps it) or (0, why not)

sub _positive ($v) {
  return defined $v && !ref $v && $v =~ /\A[1-9][0-9]*\z/
    ? (1, 0 + $v)
    : (0, 'not a positive integer');
}

sub _boolean ($v) {
  return (1, !!$v) if JSON::PP::is_bool($v);
  return (0, 'not true or false') if !defined $v || ref $v;
  return (1, !!1) if $v =~ /\A(?:true|1)\z/;
  return (1, !!0) if $v =~ /\A(?:false|0|)\z/;
  return (0, 'not true or false');
}

sub _one_of (@values) {
  my %ok = map { $_ => 1 } @values;
  return sub ($v) {
    return defined $v && !ref $v && $ok{$v}
      ? (1, $v)
      : (0, 'one of: ' . join(', ', @values));
  };
}

1;
