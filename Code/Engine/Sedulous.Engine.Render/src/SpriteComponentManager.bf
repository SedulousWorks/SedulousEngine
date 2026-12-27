using System;
using Sedulous.Scene;

namespace Sedulous.Engine.Render;

/// The pool of sprites. Owns each sprite's frame name.
class SpriteComponentManager : ResourceBindingComponentManager<SpriteComponent>
{
	protected override void OnComponentCreated(SpriteComponent* component, EntityHandle entity)
	{
		component.Frame = new String();
	}

	protected override void OnComponentDestroyed(SpriteComponent* component, EntityHandle entity)
	{
		DeleteAndNullify!(component.Frame);
	}
}
