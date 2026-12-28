package Rsnapshot::Config::Parser;
use Agentic::Strict;
use Rsnapshot::State ();
use Rsnapshot::Exit ();
use Rsnapshot::Config::Error ();
use Rsnapshot::Value ();
use Rsnapshot::Config::Directives ();
use Rsnapshot::Config::Commands ();

our $VERSION = '0.01';

sub parse_config_file {
	my $state = shift(@_);

	# an explicit argument means a config file included from another one
	my $current_config_file = shift() || $state->config_file;

	my $CONFIG = _open_config_source( $state, $current_config_file );
	my @configs = <$CONFIG>;

	# the line counter lets the user pinpoint errors precisely
	my $file_line_num = 0;
	while ( my $line = $configs[$file_line_num] ) {
		chomp($line);
		$file_line_num++;

		# set on every iteration so a recursive include resets it afterwards
		$state->set_config_file($current_config_file);

		_parse_config_line( $state, \@configs, \$file_line_num, $line );
	}

	return;
}

# the config file can be a path or a `command` that prints the config
sub _open_config_source {
	my ( $state, $current_config_file ) = @_;

	if ( $current_config_file =~ /^`(.*)`$/ ) {
		open( my $handle, "$1 |" )
			or Rsnapshot::Exit::bail( $state, "Couldn't execute \"$1\" to get config information\n");
		return $handle;
	}

	my $handle = IO::File->new($current_config_file)
		or Rsnapshot::Exit::bail( $state, "Could not open config file \"$current_config_file\"\nAre you sure you have permission?");

	return $handle;
}

# parses one logical line: joins continuations, splits on tabs, dispatches to
# the directive handler, and reports a line nobody understood
sub _parse_config_line {
	my ( $state, $configs, $line_num_ref, $line ) = @_;

	return if Rsnapshot::Value::is_comment($line);
	return if Rsnapshot::Value::is_blank($line);

	$line = _config_join_continuations( $state, $configs, $line_num_ref, $line );

	my ( $var, $value, $value2, $value3 ) = _config_split_fields( $state, $line, $$line_num_ref );
	return unless defined $var;

	_config_warn_inner_spaces( $state, $line, $value, $value2, $value3 );

	my $ok = _dispatch_directive( $state, $var, $value, $value2, $value3, $line, $$line_num_ref );

	# an unrecognised line invalidates the config file, unless a handler has
	# already reported an error for it
	if ( 1 == $state->config_perfect && 0 == $ok ) {
		Rsnapshot::Config::Error::config_err( $state, $$line_num_ref, $line );
	}

	return;
}

# runs the handler for one directive; the LVM key/value pairs are handled here
sub _dispatch_directive {
	my ( $state, $var, $value, $value2, $value3, $line, $file_line_num ) = @_;

	my $directive = Rsnapshot::Config::Directives::handler_for($var);
	if ($directive) {
		return $directive->( $state, $var, $value, $value2, $value3, $line, $file_line_num );
	}

	# cmd_* / linux_lvm_cmd_* come from a table of their own
	if ( defined Rsnapshot::Config::Commands::directive_kind($var) ) {
		my $parsed = Rsnapshot::Config::Commands::parse( $var, $value, $line );
		if ( $parsed->{ok} ) {
			$state->config->{$var} = $parsed->{value};
			return 1;
		}

		Rsnapshot::Config::Error::config_err( $state, $file_line_num, $parsed->{error} );
		return 1;
	}

	# libre LVM key/value pairs: no validation beyond the directive name
	if ( $var =~ m/^linux_lvm_cmd_(lvcreate|mount)$/
		|| $var =~ m/^linux_lvm_(vgpath|snapshotname|snapshotsize|mountpath)$/ )
	{
		$state->config->{$var} = $value;
		return 1;
	}

	return 0;
}

sub _config_join_continuations {
	my $state = shift(@_);
	my ( $configs, $line_num_ref, $line ) = @_;

	while ( defined( $configs->[$$line_num_ref] ) && $configs->[$$line_num_ref] =~ /^[\t ]+\S/ ) {
		(my $newline = $configs->[$$line_num_ref]) =~ s/^\s+|\s+$//g;
		$line = $line . "\t" . $newline;
		$$line_num_ref++;
	}

	return $line;
}

sub _config_split_fields {
	my $state = shift(@_);
	my ( $line, $file_line_num ) = @_;

	my ( $var, $value, $value2, $value3 ) = split( /\t+/, $line, 4 );

	if ( !defined($var) ) {
		Rsnapshot::Config::Error::config_err( $state,  $file_line_num, "$line - could not find a first word on this line" );
		return ();
	}

	if ( !defined($value) && $var eq $line ) {
		if ( $line =~ /\s/ ) {
			Rsnapshot::Config::Error::config_err( $state,  $file_line_num,
				"$line - missing tabs to separate words - change spaces to tabs." );
			return ();
		}

		Rsnapshot::Config::Error::config_err( $state,  $file_line_num, "$line - could not find second word on this line" );
		return ();
	}

	return ( $var, $value, $value2, $value3 );
}

sub _config_warn_inner_spaces {
	my $state = shift(@_);
	my ( $line, @fields ) = @_;

	for my $field ( grep { defined($_) && index( $_, ' ' ) == 0 } @fields ) {
		Rsnapshot::Log::print_warn( $state, "$line - extra space found between tab and $field");
	}

	return;
}

1;
