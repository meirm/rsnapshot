package Agentic::Architecture;
use strict;
use warnings;
use Carp qw(croak);
use File::Find ();
use File::Spec ();
use JSON::PP ();

our $VERSION = '0.01';

# ---------------------------------------------------------------------------
# Default policy. Everything here is overridable from a policy file.
# A rule set to a true value is enforced; a false/absent value is off.
# Numeric rules are thresholds.
# ---------------------------------------------------------------------------

my %DEFAULT_RULES = (
    # forbidden constructs (static, AST based)
    string_eval      => 1,
    symbolic_ref     => 1,
    backtick         => 1,
    shell_pipe_open  => 1,
    two_arg_open     => 1,
    system_exec      => 1,
    goto             => 1,
    tie              => 1,
    dynamic_require  => 1,
    format           => 1,
    no_strict        => 1,

    # required pragmas
    require_use      => [ 'strict', 'warnings' ],

    # metrics
    max_sub_lines    => 60,
    max_complexity   => 15,
    max_nesting      => 4,
    max_file_lines   => 600,

    # module boundaries
    forbid_modules   => [],
    layers           => [],

    # files that are the enforcement layer itself and are not audited
    exclude_paths    => [],

    # paths (relative fragments) where system/exec/readpipe calls are allowed
    allow_system_in  => [],
);

my @PRAGMAS = qw(
    strict warnings feature utf8 autodie experimental lib constant parent base
    vars integer bytes open overload if version diagnostics less re sigtrap
    subs attributes mro encoding
);

my %PRAGMA_ALIASES = (
    strict      => [ 'strict', 'Agentic::Strict', 'Modern::Perl', 'strictures', 'common::sense' ],
    warnings    => [ 'warnings', 'Agentic::Strict', 'Modern::Perl', 'strictures', 'common::sense' ],
    autodie     => [ 'autodie', 'Agentic::Strict' ],
    feature     => [ 'feature', 'Agentic::Strict' ],
);

my @SOURCE_EXTENSIONS = qw(.pm .pl .t .cgi .psgi);

# ---------------------------------------------------------------------------
# Construction
# ---------------------------------------------------------------------------

sub new {
    my ( $class, %args ) = @_;

    my $self = bless {
        root   => $args{root},
        rules  => { %DEFAULT_RULES },
        name   => 'default',
        source => undef,
    }, $class;

    if ( defined $args{policy} ) {
        $self->_load_policy( $args{policy} );
    }

    return $self;
}

sub default_rules { return { %DEFAULT_RULES } }

sub name  { $_[0]{name} }
sub root  { $_[0]{root} }
sub rules { $_[0]{rules} }
sub rule  { $_[0]{rules}{ $_[1] } }

sub _dist_root {
    my $self = shift;
    my $file = $INC{'Agentic/Architecture.pm'} or return undef;
    my ( $vol, $dir ) = File::Spec->splitpath($file);
    my $abs = File::Spec->rel2abs( File::Spec->catpath( $vol, $dir, '' ) );
    # .../lib/Agentic/ -> dist root is two levels up
    return File::Spec->rel2abs( File::Spec->catdir( $abs, File::Spec->updir, File::Spec->updir ) );
}

sub _load_policy {
    my ( $self, $policy ) = @_;

    my ( $data, $source );

    if ( ref $policy eq 'HASH' ) {
        $data   = $policy;
        $source = '<inline>';
    }
    else {
        my $path = $policy;

        if ( !-f $path && $path =~ /^[a-z0-9_-]+$/i ) {
            my @candidates;
            push @candidates, File::Spec->catfile( $self->{root}, 'policies', "$path.json" )
                if defined $self->{root};
            my $dist = $self->_dist_root;
            push @candidates, File::Spec->catfile( $dist, 'policies', "$path.json" )
                if defined $dist;

            ($path) = grep { -f $_ } @candidates;
            croak "Agentic::Architecture: policy '$policy' not found" unless defined $path;
        }

        croak "Agentic::Architecture: policy file '$path' does not exist" unless -f $path;

        open my $fh, '<', $path
            or croak "Agentic::Architecture: cannot read '$path': $!";
        my $raw = do { local $/; <$fh> };
        close $fh;

        $data = eval { JSON::PP->new->decode($raw) };
        if ( my $err = $@ ) {
            croak "Agentic::Architecture: invalid JSON in '$path': $err";
        }
        $source = $path;
    }

    croak 'Agentic::Architecture: policy must be a JSON object'
        unless ref $data eq 'HASH';

    $self->{name}   = $data->{name} // 'unnamed';
    $self->{source} = $source;

    my $rules = $data->{rules} || {};
    croak 'Agentic::Architecture: policy "rules" must be an object'
        unless ref $rules eq 'HASH';

    for my $key ( keys %$rules ) {
        croak "Agentic::Architecture: unknown policy rule '$key'"
            unless exists $DEFAULT_RULES{$key};
        $self->{rules}{$key} = $rules->{$key};
    }

    return $self;
}

# ---------------------------------------------------------------------------
# Checking
# ---------------------------------------------------------------------------

sub check_file {
    my ( $self, $path ) = @_;
    open my $fh, '<', $path
        or croak "Agentic::Architecture: cannot read '$path': $!";
    my $source = do { local $/; <$fh> };
    close $fh;
    return $self->check_source( $source, filename => $path );
}

sub check_source {
    my ( $self, $source, %meta ) = @_;

    my $file = $meta{filename} // '<string>';
    my @violations;

    require PPI;
    my $doc = PPI::Document->new( \$source );
    return $self->_violation( $file, 1, 'parse_error', 'file is not parseable Perl', 'error' )
        unless $doc;

    # The source seen by PPI has no line numbers when the document has no newline.
    my $rules = $self->{rules};

    push @violations, $self->_check_constructs( $doc, $file, $rules );
    push @violations, $self->_check_pragmas( $doc, $file, $rules );
    push @violations, $self->_check_metrics( $doc, $file, $rules );
    push @violations, $self->_check_modules( $doc, $file, $rules, %meta );

    return sort { $a->{line} <=> $b->{line} || $a->{rule} cmp $b->{rule} } @violations;
}

sub check_paths {
    my ( $self, @paths ) = @_;
    @paths = ( '.' ) unless @paths;

    my @violations;
    my %seen;

    for my $path (@paths) {
        if ( -f $path ) {
            my $rel = $self->_relative($path);
            $rel =~ s{^\./}{};
            next if $self->_is_excluded($rel);
            push @violations, $self->check_file($path);
            next;
        }

        croak "Agentic::Architecture: no such path '$path'" unless -d $path;

        my @files;
        File::Find::find(
            {
                no_chdir => 1,
                wanted   => sub {
                    my $f = $File::Find::name;
                    return unless -f $f;
                    my $rel = $self->_relative($f);
                    $rel =~ s{^\./}{};
                    return if $rel =~ m{(?:^|/)(?:\.git|blib|local|_build|node_modules)(?:/|$)};
                    return if $self->_is_excluded($rel);
                    return unless _is_source($f);
                    push @files, $f;
                },
            },
            $path
        );

        for my $f ( sort @files ) {
            push @violations, $self->check_file($f);
        }
    }

    return @violations;
}

sub _is_excluded {
    my ( $self, $rel ) = @_;
    for my $pattern ( @{ $self->{rules}{exclude_paths} || [] } ) {
        my $re = quotemeta($pattern);
        $re =~ s/\*\*/.*/g;
        $re =~ s/\\\*/[^\/]*/g;
        return 1 if $rel =~ m{\A$re\z} || $rel =~ m{(?:^|/)$re(?:/|\z)};
    }
    return 0;
}

sub _is_source {
    my $file = shift;
    for my $ext (@SOURCE_EXTENSIONS) {
        return 1 if $file =~ /\Q$ext\E$/;
    }
    return 0;
}

sub _relative {
    my ( $self, $path ) = @_;
    return $path unless defined $self->{root};
    my $root = File::Spec->rel2abs( $self->{root} );
    my $abs  = File::Spec->rel2abs($path);
    my $rel  = File::Spec->abs2rel( $abs, $root );
    return $rel;
}

# ---------------------------------------------------------------------------
# Rule: forbidden constructs
# ---------------------------------------------------------------------------

sub _violation {
    my ( $self, $file, $line, $rule, $message, $severity ) = @_;
    return {
        file     => $file,
        line     => $line // 1,
        rule     => $rule,
        message  => $message,
        severity => $severity // 'error',
    };
}

# Words that act as method names ($obj->system) are not calls to the builtin.
sub _is_method_call {
    my $token = shift;
    my $prev  = $token->sprevious_sibling;
    return 0 unless $prev;
    return 1 if $prev->isa('PPI::Token::Operator') && $prev->content eq '->';
    return 1 if $prev->isa('PPI::Token::Word')    && $prev->content eq 'sub';
    return 0;
}

# A word followed by a fat comma is a hash key, not a function call.
sub _is_hash_key {
    my $token = shift;
    my $next  = $token->snext_sibling;
    return 0 unless $next;
    return 0 unless $next->isa('PPI::Token::Operator');
    return $next->content eq '=>' || $next->content eq ',';
}

sub _builtin_calls {
    my ( $doc, $name ) = @_;
    my @found;
    for my $word ( @{ $doc->find('PPI::Token::Word') || [] } ) {
        next unless $word->content eq $name;
        next if _is_method_call($word);
        next if _is_hash_key($word);
        push @found, $word;
    }
    return @found;
}

sub _check_constructs {
    my ( $self, $doc, $file, $rules ) = @_;
    my @v;

    if ( $rules->{string_eval} ) {
        for my $word ( _builtin_calls( $doc, 'eval' ) ) {
            my $next = $word->snext_sibling;
            next if $next && $next->isa('PPI::Structure::Block');
            next if $next && $next->isa('PPI::Token::Operator')
                && ( $next->content eq '=>' || $next->content eq ',' );
            push @v, $self->_violation( $file, $word->line_number, 'string_eval',
                'string eval is forbidden; use a block eval or an explicit dispatch table' );
        }
    }

    if ( $rules->{symbolic_ref} ) {
        for my $cast ( @{ $doc->find('PPI::Token::Cast') || [] } ) {
            next unless $cast->content eq '*';
            my $next = $cast->snext_sibling;
            next unless $next
                && ( $next->isa('PPI::Structure::Block')
                    || ( $next->isa('PPI::Token::Structure') && $next->content eq '{' ) );
            push @v, $self->_violation( $file, $cast->line_number, 'symbolic_ref',
                'symbolic reference (*{...}) is forbidden; use lexical variables' );
        }
        for my $sym ( @{ $doc->find('PPI::Token::Symbol') || [] } ) {
            next unless $sym->raw_type eq '*';
            push @v, $self->_violation( $file, $sym->line_number, 'symbolic_ref',
                'typeglob access (symbol table) is forbidden; use lexical filehandles' );
        }
    }

    if ( $rules->{backtick} ) {
        for my $class (qw(PPI::Token::QuoteLike::Backtick PPI::Token::QuoteLike::Command)) {
            for my $tok ( @{ $doc->find($class) || [] } ) {
                push @v, $self->_violation( $file, $tok->line_number, 'backtick',
                    'backticks / qx are forbidden; use Agentic::Capability->run_capture' );
            }
        }
    }

    if ( $rules->{shell_pipe_open} ) {
        for my $word ( _builtin_calls( $doc, 'open' ) ) {
            my $stmt = $word->statement or next;
            my $content = $stmt->content;
            next unless $content =~ /['"]\|/ || $content =~ /['"]-\|/ || $content =~ /['"]\|\s*[^'"]*['"]/;
            push @v, $self->_violation( $file, $word->line_number, 'shell_pipe_open',
                'pipe open (process execution) is forbidden; use Agentic::Capability->run_capture' );
        }
    }

    if ( $rules->{two_arg_open} ) {
        for my $word ( _builtin_calls( $doc, 'open' ) ) {
            my $stmt = $word->statement or next;
            my $argc = _call_arg_count($stmt);
            next unless defined $argc;
            next if $argc >= 3;
            push @v, $self->_violation( $file, $word->line_number, 'two_arg_open',
                'two-argument open is forbidden (ambiguous mode); use three-argument open' );
        }
    }

    if ( $rules->{system_exec} ) {
        my $allowed = $rules->{allow_system_in} || [];
        for my $name (qw(system exec readpipe)) {
            for my $word ( _builtin_calls( $doc, $name ) ) {
                next if _in_allowed_layer( $file, $allowed );
                push @v, $self->_violation( $file, $word->line_number, 'system_exec',
                    "$name() is forbidden in application code; use Agentic::Capability" );
            }
        }
    }

    if ( $rules->{goto} ) {
        for my $word ( _builtin_calls( $doc, 'goto' ) ) {
            push @v, $self->_violation( $file, $word->line_number, 'goto',
                'goto is forbidden (unstructured control flow)' );
        }
    }

    if ( $rules->{tie} ) {
        for my $word ( _builtin_calls( $doc, 'tie' ) ) {
            push @v, $self->_violation( $file, $word->line_number, 'tie',
                'tie() is forbidden (hidden magic in every access)' );
        }
    }

    if ( $rules->{format} ) {
        for my $word ( _builtin_calls( $doc, 'format' ) ) {
            push @v, $self->_violation( $file, $word->line_number, 'format',
                'format declarations are forbidden (obsolete syntax)' );
        }
    }

    if ( $rules->{dynamic_require} ) {
        for my $inc ( @{ $doc->find('PPI::Statement::Include') || [] } ) {
            next unless ( $inc->type // '' ) eq 'require';
            next if defined $inc->module && length $inc->module;
            next if defined $inc->version && length $inc->version;    # require 5.012000;
            push @v, $self->_violation( $file, $inc->line_number, 'dynamic_require',
                'dynamic require is forbidden; declare dependencies with use' );
        }
    }

    return @v;
}

# Number of top-level comma separated arguments in a statement such as
#   open my $fh, $file            -> 2
#   open my $fh, '>', $file       -> 3
#   open( my $fh, '>', $file )    -> 3
sub _call_arg_count {
    my $stmt = shift;

    my @children = $stmt->schildren;
    my $list;
    for my $child (@children) {
        if ( $child->isa('PPI::Structure::List') ) { $list = $child; last }
    }

    my @items = $list ? $list->schildren : @children;
    my $commas = 0;
    my $seen   = 0;

    for my $item (@items) {
        if ( $item->isa('PPI::Token::Word') ) {
            $seen = 1;
            next;
        }
        next unless $seen;
        $commas++ if $item->isa('PPI::Token::Operator') && $item->content eq ',';
    }

    return undef unless $seen;
    return $commas + 1;
}

sub _in_allowed_layer {
    my ( $file, $allowed ) = @_;
    for my $pattern (@$allowed) {
        return 1 if $file =~ m{\Q$pattern\E};
    }
    return 0;
}

# ---------------------------------------------------------------------------
# Rule: pragmas
# ---------------------------------------------------------------------------

sub _used_modules {
    my $doc = shift;
    my @mods;
    for my $inc ( @{ $doc->find('PPI::Statement::Include') || [] } ) {
        my $type = $inc->type // '';
        next unless $type eq 'use' || $type eq 'require' || $type eq 'no';
        my $module = $inc->module;
        push @mods, { module => ( $module // '' ), type => $type, line => $inc->line_number };
    }
    return @mods;
}

sub _check_pragmas {
    my ( $self, $doc, $file, $rules ) = @_;
    my @v;

    my @includes = @{ $doc->find('PPI::Statement::Include') || [] };
    my @used     = map { my $m = $_->module; defined $m ? $m : '' } @includes;

    if ( $rules->{no_strict} ) {
        for my $inc (@includes) {
            next unless ( $inc->type // '' ) eq 'no';
            my $module = $inc->module // '';
            next unless $module eq 'strict' || $module eq 'warnings';

            # `no warnings 'experimental::signatures';` is a targeted, legitimate
            # directive. Bare `no warnings;` and any `no strict` are not.
            my $scoped = $module eq 'warnings'
                && $inc->schildren
                && grep { $_->isa('PPI::Token::Quote') || $_->isa('PPI::Token::QuoteLike') } $inc->schildren;

            next if $scoped;

            push @v, $self->_violation( $file, $inc->line_number, 'no_strict',
                "no $module is forbidden in application code" );
        }
    }

    my $required = $rules->{require_use};
    if ( $required && ref $required eq 'ARRAY' ) {
        for my $req (@$required) {
            my @aliases = @{ $PRAGMA_ALIASES{$req} || [$req] };
            my $found = 0;
            for my $alias (@aliases) {
                $found = 1 if grep { $_ eq $alias } @used;
            }
            next if $found;
            push @v, $self->_violation( $file, 1, 'require_use',
                "file must declare: use $req" );
        }
    }

    return @v;
}

# ---------------------------------------------------------------------------
# Rule: metrics
# ---------------------------------------------------------------------------

sub _sub_line_count {
    my $sub = shift;
    my @tokens = $sub->tokens;
    my $end = @tokens ? $tokens[-1]->line_number : $sub->line_number;
    return $end - $sub->line_number + 1;
}

sub _sub_complexity {
    my $sub = shift;
    my $complexity = 1;

    for my $node ( @{ $sub->find(
            sub {
                $_[1]->isa('PPI::Token::Word')
                    && $_[1]->content =~ /^(?:if|unless|while|until|for|foreach|elsif|given|when|and|or|xor)$/
                    && !_is_method_call( $_[1] );
            }
        ) || [] } ) {
        $complexity++;
    }

    for my $op ( @{ $sub->find('PPI::Token::Operator') || [] } ) {
        my $c = $op->content;
        $complexity++ if $c eq '&&' || $c eq '||' || $c eq '?' || $c eq '//';
    }

    return $complexity;
}

sub _max_nesting {
    my $node = shift;
    my $depth = 0;
    my $max   = 0;

    my @queue = ( [ $node, 0 ] );
    while ( my $item = shift @queue ) {
        my ( $el, $d ) = @$item;
        my @children = $el->isa('PPI::Node') ? $el->children : ();
        if ( $el->isa('PPI::Structure::Block') ) {
            my $nd = $d + 1;
            $max = $nd if $nd > $max;
            push @queue, [ $_, $nd ] for @children;
        }
        else {
            push @queue, [ $_, $d ] for @children;
        }
    }

    return $max;
}

sub _check_metrics {
    my ( $self, $doc, $file, $rules ) = @_;
    my @v;

    if ( $rules->{max_file_lines} ) {
        my @lines = split /\n/, $doc->serialize, -1;
        my $count = scalar @lines;
        if ( $count > $rules->{max_file_lines} ) {
            push @v, $self->_violation( $file, 1, 'max_file_lines',
                "file is $count lines, limit is $rules->{max_file_lines} lines" );
        }
    }

    for my $sub ( @{ $doc->find('PPI::Statement::Sub') || [] } ) {
        my $name = $sub->name // '<anon>';
        my $line = $sub->line_number;

        if ( $rules->{max_sub_lines} ) {
            my $len = _sub_line_count($sub);
            if ( $len > $rules->{max_sub_lines} ) {
                push @v, $self->_violation( $file, $line, 'max_sub_lines',
                    "sub $name is $len lines, limit is $rules->{max_sub_lines} lines" );
            }
        }

        if ( $rules->{max_complexity} ) {
            my $cc = _sub_complexity($sub);
            if ( $cc > $rules->{max_complexity} ) {
                push @v, $self->_violation( $file, $line, 'max_complexity',
                    "sub $name has cyclomatic complexity $cc, limit is $rules->{max_complexity}" );
            }
        }

        if ( $rules->{max_nesting} ) {
            my $nest = _max_nesting($sub);
            if ( $nest > $rules->{max_nesting} ) {
                push @v, $self->_violation( $file, $line, 'max_nesting',
                    "sub $name nests $nest blocks, limit is $rules->{max_nesting}" );
            }
        }
    }

    return @v;
}

# ---------------------------------------------------------------------------
# Rule: module boundaries (forbid_modules / layers)
# ---------------------------------------------------------------------------

sub _module_to_path {
    my $module = shift;
    $module =~ s{::}{/}g;
    return "lib/$module.pm";
}

sub _layer_for {
    my ( $self, $file, $layers ) = @_;

    my $rel = $self->_relative($file);
    $rel =~ s{^\./}{};

    for my $layer (@$layers) {
        my $prefix = $layer->{path} or next;
        return $layer if $rel =~ m{^\Q$prefix\E(?:/|$)};
    }
    return undef;
}

sub _module_allowed {
    my ( $module, $patterns ) = @_;
    for my $pattern (@$patterns) {
        my $re = quotemeta($pattern);
        $re =~ s/\\\*/.*/g;
        return 1 if $module =~ /^$re/;
    }
    return 0;
}

sub _is_pragma_or_core {
    my $module = shift;
    return 1 if grep { $_ eq $module } @PRAGMAS;
    return 1 if $module eq 'Agentic::Strict' || $module eq 'Agentic::Contract';
    return 1 if $module =~ /^v\d/;
    return 1 if $module =~ /^(?:perl|Config|Errno|Data::Dumper|Scalar::Util|List::Util|POSIX|File::Spec|File::Basename|File::Path|Time::HiRes|Time::Local|JSON::PP|Encode|MIME::Base64|Digest::SHA|Digest::MD5|Storable|Text::CSV(?:_PP)?|Carp|Test::More|Test2::\w+)$/;
    return 0;
}

sub _check_modules {
    my ( $self, $doc, $file, $rules, %meta ) = @_;
    my @v;

    my @used = grep { ( $_->{type} eq 'use' || $_->{type} eq 'require' ) && length $_->{module} }
        _used_modules($doc);

    my @forbid = @{ $rules->{forbid_modules} || [] };

    my $layer = $self->_layer_for( $file, $rules->{layers} || [] );
    if ($layer) {
        push @forbid, @{ $layer->{forbid_modules} || [] };
    }

    for my $use (@used) {
        my $module = $use->{module};

        for my $pattern (@forbid) {
            my $re = quotemeta($pattern);
            $re =~ s/\\\*/.*/g;
            if ( $module =~ /^$re/ ) {
                push @v, $self->_violation( $file, $use->{line}, 'forbid_modules',
                    "module $module is forbidden here" );
            }
        }

        if ( $layer && $layer->{may_use} && !_is_pragma_or_core($module) ) {
            unless ( _module_allowed( $module, $layer->{may_use} ) ) {
                push @v, $self->_violation( $file, $use->{line}, 'layers',
                    "module $module is not allowed in layer $layer->{path} (may_use: "
                        . join( ', ', @{ $layer->{may_use} } ) . ')' );
            }
        }
    }

    return @v;
}

# ---------------------------------------------------------------------------
# Reporting
# ---------------------------------------------------------------------------

sub format_violation {
    my ( $self, $v ) = @_;
    my $sev = uc( $v->{severity} // 'error' );
    return sprintf "%s:%d: [%s] %s: %s", $v->{file}, $v->{line}, $sev, $v->{rule}, $v->{message};
}

sub report {
    my ( $self, @violations ) = @_;
    return '' unless @violations;
    return join "\n", map { $self->format_violation($_) } @violations;
}

1;

__END__

=head1 NAME

Agentic::Architecture - static architectural policy enforcement for Perl

=head1 SYNOPSIS

    use Agentic::Architecture;

    my $arch = Agentic::Architecture->new(
        policy => 'policies/default.json',
        root   => '.',
    );

    my @violations = $arch->check_paths('lib', 'bin', 't');
    if (@violations) {
        print $arch->report(@violations), "\n";
        exit 1;
    }

=head1 DESCRIPTION

C<Agentic::Architecture> parses Perl source with L<PPI> and enforces structural
rules that C<perl -c> cannot check: forbidden constructs, required pragmas,
size and complexity limits, and module boundaries between layers.

Policies are JSON files (see C<policies/>). Every rule can be toggled per
project, and layer rules express "the domain layer may not use DBI".

=head1 RULES

See F<policies/README.md> for the full list with descriptions.

=head1 SEE ALSO

L<Agentic::Strict>, L<Agentic::Contract>, L<Agentic::Capability>

=cut
