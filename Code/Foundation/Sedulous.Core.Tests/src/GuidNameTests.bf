using System;

namespace Sedulous.Core.Tests;

/// A name's Guid (Guid.FromName): RFC 9562's SHA-256 form, the same for the same space and name.
static class GuidNameTests
{
	[Test]
	public static void ANamesGuidIsTheRfcsSha256FormTheSameForTheSameSpaceAndName()
	{
		// RFC 9562, Appendix B.2: the DNS namespace and "www.example.com".
		let dns = Guid.Parse("6ba7b810-9dad-11d1-80b4-00c04fd430c8").Value;
		let named = Guid.FromName(dns, "www.example.com");
		Test.Assert(named == Guid.Parse("5c146b14-3c52-8afd-938a-375d0df1fbf6").Value);
		Test.Assert(Guid.FromName(dns, "www.example.com") == named);
		Test.Assert(Guid.FromName(dns, "www.example.org") != named);
		Test.Assert(Guid.FromName(Guid.Parse("00000000-0000-0001-0000-000000000002").Value, "www.example.com") != named);
		let text = named.ToString(.. scope .(), 'D');
		Test.Assert(text[14] == '8', "version 8");
		Test.Assert((text[19] >= '8') && (text[19] <= 'b'), "the RFC's variant");
	}

	[Test]
	public static void AGuidNamedByAGuidHashesItsSixteenBytesHighWordFirst()
	{
		// A fixed vector: it pins the order the name's bytes are hashed in.
		let space = Guid.Parse("6ba7b811-9dad-11d1-80b4-00c04fd430c8").Value;
		let name = Guid.Parse("0f8fad5b-d9cb-469f-a165-70867728950e").Value;
		Test.Assert(Guid.FromName(space, name) == Guid.Parse("55dfefbc-6978-8810-af45-652a7475ab36").Value);
		Test.Assert(Guid.FromName(name, space) != Guid.FromName(space, name));
	}
}
