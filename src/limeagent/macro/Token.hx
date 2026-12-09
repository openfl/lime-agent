package limeagent.macro;

/**
	The per-user web token, compiled into web builds so a page can prove itself to the relay. Only `WebLink` calls
	this, so the token is in no native binary.
**/
class Token {
	public static macro function web():haxe.macro.Expr.ExprOf<String> {
		return macro $v{limeagent.WebToken.read()};
	}
}
