namespace Sedulous.Xml;

/// What the parser keeps and what it checks.
struct XmlParseSettings
{
	/// Keep text nodes that are entirely whitespace. Off by default, because indentation
	/// between elements is formatting rather than content, and keeping it puts a text node
	/// between every pair of siblings.
	public bool PreserveWhitespace = false;
	/// Parse comments and processing instructions but do not attach them. The syntax is
	/// still checked either way, so a malformed one is still an error.
	public bool IgnoreComments = false;
	public bool IgnoreProcessingInstructions = false;
	public bool ValidateNamespaces = true;
	/// Stops the parse once the root element holds this many child elements (nought: no limit).
	/// The text after them is not read, so a document cut off there parses, and the rest is not
	/// checked. For reading a document's leading elements without parsing all of it.
	public uint32 RootElementLimit = 0;

	public static XmlParseSettings Default => .();
}
