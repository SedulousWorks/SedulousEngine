using Sedulous.RHI;

namespace Sedulous.RHI.Null;

class NullQuerySet : IQuerySet
{
	private QuerySetDesc mDesc;

	public QueryType Type => mDesc.Type;
	public uint32 Count => mDesc.Count;
	/// The device's Describe answers this.
	public QuerySetDesc* DescPtr => &mDesc;

	public void Initialize(QuerySetDesc desc)
	{
		mDesc = desc;
	}
}
